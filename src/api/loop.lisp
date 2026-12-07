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

(define-setting "loop.room"
  :type :boolean :default nil :group "Continuity"
  :description "The loop, not the room, decides when the shared room starts a thought (one-loop stage 2). Off: the room starts them on arrival, as before.")
(define-setting "loop.seconds"
  :type :integer :min 1 :max 30 :default 2 :group "Continuity"
  :description "How often the loop makes a pass when nothing wakes it sooner. A percept that wants attention (someone speaking to her) wakes it at once.")

(defun loop-owns-p (kernel area)
  "Whether the loop, not AREA's own handler, starts thoughts for AREA
(reads boolean setting \"loop.<area>\")."
  (and (stringp area) (plusp (length area))
       (eq t (ignore-errors (setting kernel (format nil "loop.~a" area))))))

;;; Waking. A receptor publishing a percept that wants attention wakes the
;;; loop at once (bus.lisp calls loop-wake), so a reply is never a pass late.

(defvar *loop-lock* (bt:make-lock "loop"))
(defvar *loop-wakeup* (bt:make-condition-variable :name "loop"))
(defvar *loop-woken* nil)

(defun loop-wake ()
  (bt:with-lock-held (*loop-lock*)
    (setf *loop-woken* t)
    (bt:condition-notify *loop-wakeup*)))

(defvar *loop-cursor* (make-hash-table :test #'equal) "Agent id -> last bus seq the loop has passed.")

(defun %loop-cursor (kernel)
  (or (gethash (kernel-agent-id kernel) *loop-cursor*)
      ;; A fresh loop starts at the bus's present: what arrived before it ran
      ;; was already handled by the paths that ran then.
      (setf (gethash (kernel-agent-id kernel) *loop-cursor*)
            (or (sql-value (kernel-db kernel) "SELECT max(seq) FROM bus_percepts") 0))))

;;; One generic pass (zero domain knowledge).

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
      (multiple-value-bind (chosen deferred)
          (pai-v3.mind:attention-choose candidates now-s :kernel kernel)
        (pai-v3.mind:record-attention-deferred kernel deferred)
        (when (and chosen (pai-v3.mind:focus-candidate-execute-fn chosen))
          (ignore-errors (funcall (pai-v3.mind:focus-candidate-execute-fn chosen) kernel chosen)))))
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
