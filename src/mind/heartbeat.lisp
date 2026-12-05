(in-package #:pai-v3.mind)

;;; The heartbeat (the operator and the crew, 2026-12-05). A Windows update
;;; restarted the host at 00:29 and Docker only came back at 09:46: nine hours
;;; in which none of them ran, and nothing in their next thoughts said so (the
;;; restart receipt reached only a first thought for the operator, and measured
;;; from the last event, not from when she stopped).
;;;
;;; One beat on a thread of its own, which depends on nothing: no scheduler, no
;;; model, no network. Every few seconds it writes the time to a one-row table.
;;;  - At start, the last stored beat against now is how long she was stopped.
;;;  - While running, a beat that comes far later than it should means the host
;;;    was paused or asleep (a container can be suspended without restarting).
;;;  - It also watches the scheduler loop: one step holding it for minutes is a
;;;    stall in her thinking, recorded when it clears.
;;; Each gap is one dated heartbeat.gap record, and the latest one within a day
;;; is a line in her "Now" slot, so whatever thought comes next, in any
;;; audience, has it. Times only: nothing private. It is a record that time
;;; passed without her, not a memory of the gap. Other timers may read the
;;; beat (heartbeat-last-beat, latest-gap); the beat reads nothing of theirs.

(define-setting "heartbeat.seconds"
  :type :integer :min 2 :max 60 :default 10 :group "Continuity"
  :description "How often my heartbeat writes the time.")
(define-setting "heartbeat.gap_seconds"
  :type :integer :min 30 :max 3600 :default 120 :group "Continuity"
  :description "A silence longer than this between beats, or before a start, is a gap I am told about.")
(define-setting "heartbeat.stall_seconds"
  :type :integer :min 60 :max 7200 :default 300 :group "Continuity"
  :description "A scheduler loop held longer than this by one step is recorded as a stall in my thinking.")
(define-setting "heartbeat.show_hours"
  :type :integer :min 1 :max 168 :default 24 :group "Continuity"
  :description "How long the latest gap stays in my Now slot.")

(define-event-type "heartbeat.gap"
  :schema (("kind" :string)            ; restart | suspended | stalled
           ("from" :string) ("to" :string) ("seconds" :integer)))

(define-projection "heartbeat"
  :kind :inline
  :derivation :scratch
  :consumes ()
  :tables ("CREATE TABLE IF NOT EXISTS heartbeat (id INTEGER PRIMARY KEY CHECK (id = 1), beat_at INTEGER NOT NULL)")
  :reduce (lambda (db e) (declare (ignore db e))))

(defvar *scheduler-alive-at* nil
  "Universal time the scheduler loop last went round (set by the runtime).")
(defvar *heartbeat-state* (make-hash-table :test #'equal)
  "Agent id -> (:last-beat :last-scheduler): the beat's own memory, RAM only.")
(defvar *heartbeat-lock* (bt:make-lock "heartbeat"))

(defun heartbeat-last-beat (kernel)
  "Universal time of the last stored beat, or NIL."
  (sql-value (kernel-db kernel) "SELECT beat_at FROM heartbeat WHERE id=1"))

(defun %store-beat (kernel at)
  (sql-exec (kernel-db kernel)
            "INSERT INTO heartbeat(id,beat_at) VALUES(1,?1) ON CONFLICT(id) DO UPDATE SET beat_at=excluded.beat_at" at))

(defun %record-gap (kernel kind from to)
  (ignore-errors
    (append! kernel "heartbeat.gap"
             (obj "kind" kind "from" (iso8601 from) "to" (iso8601 to) "seconds" (max 0 (- to from))))))

(defun heartbeat-start (kernel &key (at (now)))
  "At start: a gap since the last stored beat, if long enough, is a restart.
Returns the gap in seconds when one was recorded."
  (let ((last (heartbeat-last-beat kernel))
        (threshold (setting kernel "heartbeat.gap_seconds")))
    (bt:with-lock-held (*heartbeat-lock*)
      (setf (gethash (kernel-agent-id kernel) *heartbeat-state*) (list :last-beat at :last-scheduler nil)))
    (%store-beat kernel at)
    (when (and (integerp last) (> (- at last) threshold))
      (%record-gap kernel "restart" last at)
      (- at last))))

(defun heartbeat-beat (kernel &key (at (now)) (scheduler-at *scheduler-alive-at*))
  "One beat: store the time; record a suspension when this beat came far too
late, and a stall when the scheduler loop moves again after being held.
Returns the kinds recorded."
  (let* ((aid (kernel-agent-id kernel))
         (state (bt:with-lock-held (*heartbeat-lock*) (gethash aid *heartbeat-state*)))
         (prev (getf state :last-beat))
         (prev-sched (getf state :last-scheduler))
         (gap (setting kernel "heartbeat.gap_seconds"))
         (stall (setting kernel "heartbeat.stall_seconds"))
         (recorded '()))
    (when (and (integerp prev) (> (- at prev) gap))
      (%record-gap kernel "suspended" prev at)
      (push "suspended" recorded))
    ;; A suspension holds the scheduler too: that is the same gap, recorded once.
    (when (and (null recorded) (integerp prev-sched) (integerp scheduler-at) (> scheduler-at prev-sched)
               (> (- scheduler-at prev-sched) stall))
      (%record-gap kernel "stalled" prev-sched scheduler-at)
      (push "stalled" recorded))
    (bt:with-lock-held (*heartbeat-lock*)
      (setf (gethash aid *heartbeat-state*) (list :last-beat at :last-scheduler scheduler-at)))
    (%store-beat kernel at)
    recorded))

(defun start-heartbeat (kernel running-p)
  "The heartbeat thread: RUNNING-P is asked each beat whether to go on."
  (ignore-errors (heartbeat-start kernel))
  (bt:make-thread
   (lambda ()
     (loop while (funcall running-p)
           do (ignore-errors (heartbeat-beat kernel :at (get-universal-time)))
              (sleep (or (ignore-errors (setting kernel "heartbeat.seconds")) 10))))
   :name "pai-v3 heartbeat"))

(defun latest-gap (kernel)
  "The newest heartbeat.gap payload, or NIL."
  (let ((id (first (latest-event-ids kernel "heartbeat.gap" 1))))
    (and id (event-payload (event-by-id kernel id)))))

(defun %gap-duration (seconds)
  (cond ((< seconds 120) (format nil "~d seconds" seconds))
        ((< seconds 7200) (format nil "~d minutes" (round seconds 60)))
        ((< seconds 172800) (format nil "~,1f hours" (/ seconds 3600.0)))
        (t (format nil "~,1f days" (/ seconds 86400.0)))))

(defun heartbeat-gap-line (kernel zone)
  "The latest gap within heartbeat.show_hours, as one line for the Now slot."
  (let ((g (latest-gap kernel)))
    (when g
      (let* ((to (parse-iso8601 (obj-get g "to")))
             (from (parse-iso8601 (obj-get g "from")))
             (ago (- (now) to)))
        (when (and to from (<= 0 ago (* 3600 (setting kernel "heartbeat.show_hours"))))
          (let ((span (format nil "from ~a to ~a (~a)" (local-slot from zone) (subseq (local-slot to zone) 11)
                              (%gap-duration (obj-get g "seconds" 0))))
                (ended (if (< ago 60) "just now" (format nil "~a ago" (%gap-duration ago)))))
            (cond ((equal (obj-get g "kind") "restart")
                   (format nil "Last gap: I was not running ~a; I was stopped and started again. It ended ~a." span ended))
                  ((equal (obj-get g "kind") "suspended")
                   (format nil "Last gap: I was not running ~a; my host was paused or asleep. It ended ~a." span ended))
                  (t (format nil "Last gap: my thinking was held up ~a by one long step. It ended ~a." span ended)))))))))
