(in-package #:pai-v3.api)

;;; The loop (docs/design/one-loop.md, stage 2b; Dagney and Gemini, 2026-12-07).
;;;
;;; One thread per agent, beside the heartbeat. Each pass:
;;;   1. Drain recorded percepts from the bus since the cursor.
;;;   2. Fold each percept into the agent's current situation (situation.lisp,
;;;      which evaluates perceptors internally).
;;;   3. Advance situation decay against the heartbeat's latest-gap.
;;;   4. Collect generic focus-candidates from all registered integrations
;;;      (room, future chat/concerns/docket/schedules/places).
;;;   5. Call ATTENTION-CHOOSE (one decision point, declarative policies) and
;;;      record any deferred candidates for starvation observability.
;;;   6. Execute the winning candidate, if any.
;;;
;;; STRICT BOUNDARY (Kimi's declarative-policy rule): this file holds ZERO
;;; domain branches — no room, chat, docket, concern, or mail knowledge.

(define-setting "loop.enabled"
  :type :boolean :default nil :group "Continuity"
  :description "Master switch for the One-Loop architecture: enables all loop areas (room, stream, bookmarks, chat, quiet, events, context) as one unified stream.")
(define-setting "loop.room"
  :type :boolean :default nil :group "Continuity"
  :description "The loop, not the room, decides when the shared room starts a thought (one-loop stage 2). Off: the room starts them on arrival, as before.")
(define-setting "loop.stream"
  :type :boolean :default nil :group "Continuity"
  :description "Route winning focus candidates through the single System-2 stream with step-boundary steering and bookmarked preemption (one-loop stage 3).")
(define-setting "loop.seconds"
  :type :integer :min 1 :max 30 :default 2 :group "Continuity"
  :description "How often the loop makes a pass when nothing wakes it sooner. A percept that wants attention (someone speaking to her) wakes it at once.")

(defun loop-owns-p (kernel area)
  "Whether the loop, not AREA's own handler, starts thoughts for AREA
(true when master loop.enabled is on, or when individual setting loop.<area> is on)."
  (and (stringp area) (plusp (length area))
       (or (eq t (ignore-errors (setting kernel "loop.enabled")))
           (eq t (ignore-errors (setting kernel (format nil "loop.~a" area)))))))

;;; Waking. A receptor publishing a percept that wants attention wakes the
;;; loop at once (bus.lisp calls loop-wake), so a reply is never a pass late.

(defvar *loop-lock* (bt:make-lock "loop"))
(defvar *loop-wakeup* (bt:make-condition-variable :name "loop"))
(defvar *loop-woken* nil)

(defun loop-wake ()
  (bt:with-lock-held (*loop-lock*)
    (setf *loop-woken* t)
    (bt:condition-notify *loop-wakeup*)))

(setf pai-v3.mind:*stream-wake-hook* #'loop-wake)

(defvar *loop-cursor* (make-hash-table :test #'equal) "Agent id -> last bus seq the loop has passed.")

(defun %loop-cursor (kernel)
  (or (gethash (kernel-agent-id kernel) *loop-cursor*)
      ;; A fresh loop starts at the bus's present: what arrived before it ran
      ;; was already handled by the paths that ran then.
      (setf (gethash (kernel-agent-id kernel) *loop-cursor*)
            (or (sql-value (kernel-db kernel) "SELECT max(seq) FROM bus_percepts") 0))))

;;; One generic pass (zero domain knowledge).

(defun %live-thought-p (kernel thought-id)
  "True iff THOUGHT-ID names a queued or running thought in KERNEL's store."
  (when (integerp thought-id)
    (let ((row (ignore-errors (pai-v3.mind::thought-row kernel thought-id))))
      (and row (member (getf row :status) '("queued" "running") :test #'string=)))))

(defun %reconcile-stream-active (kernel)
  "Self-heal: if the active stream focus points to a thought that no longer
exists or has already ended/failed/parked, release the stream so it never wedges."
  (let ((active (pai-v3.mind:stream-current kernel)))
    (when active
      (let ((tid (pai-v3.mind:stream-focus-thought-id active)))
        (cond
          ((and tid (not (%live-thought-p kernel tid)))
           (pai-v3.mind:stream-complete
            kernel :focus-id (pai-v3.mind:stream-focus-id active)
            :generation (pai-v3.mind:stream-focus-generation active)))
          ;; Asked to yield while it waits out a failed call's retry: it has no
          ;; step boundary until the retry runs, so it parks now (the operator,
          ;; 12-14: three retries of a runaway call held his turn 20 minutes).
          ((and tid (eq (pai-v3.mind:stream-focus-state active) :preempting)
                (%waiting-on-retry-p kernel tid))
           (let ((thought (pai-v3.mind::thought-row kernel tid))
                 (why (pai-v3.mind:stream-ack-preempt kernel :thought-id tid)))
             (pai-v3.mind::conclude kernel thought "thought.parked"
                                    (obj "reason" (format nil "preempted while waiting to retry: ~a"
                                                          (or (and (hash-table-p why) (obj-get why "why")) "preempted")))
                                    "(Paused by stream preemption)"))))))))

(defun %waiting-on-retry-p (kernel thought-id)
  "True when THOUGHT-ID's work is queued again after a failure, not running."
  (eq t (and (sql-value (kernel-db kernel)
                        "SELECT 1 FROM v3_work WHERE handler=?1 AND entity=?2 AND status=?3 AND attempts>0 LIMIT 1"
                        "thought" (princ-to-string thought-id) "queued")
             t)))

(defun %loop-dispatch-stream (kernel chosen deferred now-s)
  "Route CHOSEN through the single System-2 stream (stage 3, zero domain code)."
  (%reconcile-stream-active kernel)
  (let* ((pol (pai-v3.mind:find-focus-policy (pai-v3.mind:focus-candidate-policy-ref chosen)))
         (active (pai-v3.mind:stream-current kernel))
         (action (pai-v3.mind:stream-decide active chosen pol)))
    (case action
      (:start
       (pai-v3.mind:attention-absorb-siblings kernel chosen)
       (let* ((focus (pai-v3.mind:stream-start kernel chosen pol :now now-s))
              (fn (pai-v3.mind:focus-candidate-execute-fn chosen))
              (res (when fn (ignore-errors (funcall fn kernel chosen)))))
         (if (and (integerp res) (%live-thought-p kernel res))
             (pai-v3.mind:stream-attach-thought
              kernel (pai-v3.mind:stream-focus-id focus)
              (pai-v3.mind:stream-focus-generation focus) res)
             ;; Synchronous, quiet, or already-finished execution: release stream immediately.
             (pai-v3.mind:stream-complete
              kernel :focus-id (pai-v3.mind:stream-focus-id focus)
              :generation (pai-v3.mind:stream-focus-generation focus))))
       (pai-v3.mind:record-attention-deferred kernel deferred))
      (:steer
       (pai-v3.mind:stream-steer
        kernel (format nil "[Stream steer: ~a (~a)]"
                       (pai-v3.mind:focus-candidate-policy-ref chosen)
                       (pai-v3.mind:focus-candidate-id chosen)))
       (pai-v3.mind:record-attention-deferred kernel deferred))
      (:preempt
       (pai-v3.mind:stream-request-preempt
        kernel (format nil "outranked-by:~a" (pai-v3.mind:focus-candidate-policy-ref chosen))
        :replacement chosen :now now-s)
       (pai-v3.mind:record-attention-deferred
        kernel (cons (list :id (pai-v3.mind:focus-candidate-id chosen)
                           :policy (pai-v3.mind:focus-candidate-policy-ref chosen)
                           :reason "waiting-preempt"
                           :since now-s :waited-s 0)
                     deferred)))
      (otherwise
       (pai-v3.mind:record-attention-deferred
        kernel (cons (list :id (pai-v3.mind:focus-candidate-id chosen)
                           :policy (pai-v3.mind:focus-candidate-policy-ref chosen)
                           :reason (if (eq action :wait-preempt) "waiting-preempt" "stream-busy")
                           :since now-s :waited-s 0)
                     deferred))))))

(defun loop-pass (kernel)
  "Drain the bus since the last pass, fold into situation, and run one
declarative attention decision over all registered candidate sources.
Returns how many percepts were drained."
  (let* ((after (%loop-cursor kernel))
         (percepts (pai-v3.mind:bus-read kernel :after after :limit 200))
         (now-s (now)))
    (dolist (p percepts)
      (setf (gethash (kernel-agent-id kernel) *loop-cursor*) (obj-get p "seq"))
      (ignore-errors (pai-v3.mind:situation-ingest kernel p nil :now now-s)))
    (ignore-errors (pai-v3.mind:situation-tick kernel :now now-s))
    (let ((candidates (pai-v3.mind:collect-focus-candidates kernel :now now-s)))
      (multiple-value-bind (chosen deferred covered)
          (pai-v3.mind:attention-choose candidates now-s :kernel kernel)
        (when covered
          (pai-v3.mind:attention-absorb-list kernel covered))
        (cond
          ((and chosen (loop-owns-p kernel "stream"))
           (%loop-dispatch-stream kernel chosen deferred now-s))
          (t
           (pai-v3.mind:record-attention-deferred kernel deferred)
           (when (and chosen (pai-v3.mind:focus-candidate-execute-fn chosen))
             (pai-v3.mind:attention-absorb-siblings kernel chosen)
             (let ((res (ignore-errors (funcall (pai-v3.mind:focus-candidate-execute-fn chosen) kernel chosen))))
               (when (and (integerp res) (pai-v3.mind:focus-candidate-coalesce-key chosen))
                 (pai-v3.mind:record-attention-settled
                  kernel (pai-v3.mind:focus-candidate-coalesce-key chosen) :now now-s))))))))
    (length percepts)))

(defun start-loop (kernel running-p)
  "The loop thread: a pass every loop.seconds, or at once when woken."
  (%loop-cursor kernel)
  (bt:make-thread
   (lambda ()
     (loop while (funcall running-p)
           do (ignore-errors (loop-pass kernel))
              (bt:with-lock-held (*loop-lock*)
                (unless *loop-woken*
                  (bt:condition-wait *loop-wakeup* *loop-lock*
                                     :timeout (or (ignore-errors (setting kernel "loop.seconds")) 2)))
                (setf *loop-woken* nil))))
   :name "pai-v3 loop"))
