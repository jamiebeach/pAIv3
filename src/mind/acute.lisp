(in-package #:pai-v3.mind)

;;; Acute delivery (bead v3-j2u.7; docs/design/continuity-and-becoming.md 1.2,
;;; Rev 2, crew-agreed 2026-11-21). The replay bench found that where an urgent
;;; thing arrives decides whether it is acted on: read past in the stream (0/8),
;;; acted on at the head of the task (8/8). So urgency is declared by its source,
;;; when the change arrives, never judged from salience, and the now stays
;;; neutral: nothing here reads or writes it.
;;;
;;; An item is raised once, by a source the agent consents to
;;; (acute.allowed_sources, theirs to change). It reaches them once:
;;; - if a thought of theirs for that audience is running, at its next tool call,
;;;   as a step note ("Brought to mind by this call");
;;; - otherwise, or if that thought ends without another tool call, it starts a
;;;   noticing thought of its own with the item at the head of the task.
;;; Consume-once, per item; a per-source cap per hour, so a flapping source can
;;; never take over every step.

(defparameter +acute-sources+ '("operator_urgent" "carried_due" "watch_for" "safety_sensor"))

(define-setting "acute.allowed_sources"
  :type :array :default (list "operator_urgent" "carried_due") :group "Thinking" :changed-by (:agent)
  :validate (lambda (v)
              (unless (and (listp v) (every (lambda (s) (member s +acute-sources+ :test #'equal)) v))
                (format nil "a list drawn from ~{~a~^, ~}" +acute-sources+)))
  :description "Which sources may break into what I am doing with something urgent: operator_urgent (the operator marked it urgent), carried_due (something I carry has come due), watch_for (a change I am watching for), safety_sensor (off until a sensor exists). Anything else waits until I look.")

(defparameter *acute-per-source-per-hour* 3)
(defparameter *acute-fallback-after* 45 "Seconds before an undelivered item may start its own thought, when no thought for its audience is running.")
(defparameter *acute-longest-wait* 600 "Seconds after which an undelivered item starts its own thought even while one runs.")

(define-event-type "acute.raised"
  :schema (("item_key" :string) ("source" :string) ("audience" :string) ("summary" :string)
           ("prompt" :string :optional)))   ; the fallback thought's task, when the source has a fuller one
(define-event-type "acute.delivered"
  :schema (("item_key" :string) ("thought_id" :integer) ("via" :string)))   ; step_note | fallback_thought

(define-projection "acute"
  :kind :inline
  :consumes ("acute.raised" "acute.delivered")
  :tables ("CREATE TABLE IF NOT EXISTS acute_items (item_key TEXT PRIMARY KEY, source TEXT NOT NULL, audience TEXT NOT NULL, summary TEXT NOT NULL, prompt TEXT, raised_at TEXT NOT NULL, thought_id INTEGER, via TEXT, delivered_at TEXT)"
           "CREATE INDEX IF NOT EXISTS acute_items_pending_idx ON acute_items(via,audience,raised_at)"
           "CREATE INDEX IF NOT EXISTS acute_items_source_idx ON acute_items(source,raised_at)")
  :entity (lambda (e) (obj-get (event-payload e) "item_key"))
  :reduce
  (lambda (db e)
    (let ((p (event-payload e)))
      (if (string= (event-type e) "acute.raised")
          (sql-exec db "INSERT OR IGNORE INTO acute_items(item_key,source,audience,summary,prompt,raised_at,via) VALUES(?1,?2,?3,?4,?5,?6,'pending')"
                    (obj-get p "item_key") (obj-get p "source") (obj-get p "audience") (obj-get p "summary")
                    (obj-get p "prompt") (event-at e))
          (sql-exec db "UPDATE acute_items SET thought_id=?2,via=?3,delivered_at=?4 WHERE item_key=?1 AND via='pending'"
                    (obj-get p "item_key") (obj-get p "thought_id") (obj-get p "via") (event-at e))))))

(defun %running-thought (kernel audience)
  (sql-value (kernel-db kernel) "SELECT id FROM thoughts WHERE status='running' AND audience=?1 ORDER BY id DESC LIMIT 1" audience))

(defun %acute-turn-thought-id (item-key)
  "For an urgent operator turn key \"turn:<eid>:thought:<tid>\", return TID or NIL."
  (let ((pos (and (stringp item-key) (search ":thought:" item-key))))
    (and pos (ignore-errors (parse-integer item-key :start (+ pos 9))))))

(defun %acute-queued-turn-thought-p (kernel item-key)
  "True when ITEM-KEY names an operator turn whose responding thought is already queued."
  (let ((tid (%acute-turn-thought-id item-key)))
    (and tid
         (equal "queued" (sql-value (kernel-db kernel) "SELECT status FROM thoughts WHERE id=?1 LIMIT 1" tid)))))

(defun raise-acute (kernel source item-key summary &key (audience "operator") prompt defer-fallback)
  "Raise ITEM-KEY from SOURCE as acute. Returns :RAISED, or :REFUSED (not a
source they consent to), :DUPLICATE (already raised) or :CAPPED (the source's
hourly cap is reached; watch_for is exempt when opted in). With no thought
running for AUDIENCE it starts one now unless DEFER-FALLBACK is true (used when
an urgent operator turn already queued its own responding thought)."
  (let ((db (kernel-db kernel)))
    (cond ((not (member source (coerce (or (setting kernel "acute.allowed_sources") '()) 'list) :test #'equal)) :refused)
          ((sql-value db "SELECT 1 FROM acute_items WHERE item_key=?1 LIMIT 1" item-key) :duplicate)
          ((and (not (equal source "watch_for"))
                (>= (or (sql-value db "SELECT count(*) FROM acute_items WHERE source=?1 AND raised_at>=?2 LIMIT 1"
                                   source (iso8601 (- (now) 3600)))
                        0)
                    *acute-per-source-per-hour*))
           :capped)
          (t (let ((payload (obj "item_key" item-key "source" source "audience" audience
                                 "summary" (subseq summary 0 (min 400 (length summary))))))
               (when prompt (setf (gethash "prompt" payload) prompt))
               (append! kernel "acute.raised" payload))
             (when (and (not defer-fallback) (not (%running-thought kernel audience)))
               (%acute-fallback kernel item-key))
             :raised))))

(defun %acute-line (source summary)
  (format nil "Urgent, ~a: ~a This came while you were in the middle of something; decide whether it comes first."
          (cond ((equal source "operator_urgent") "the operator marked it so")
                ((equal source "carried_due") "something you carry has come due")
                ((equal source "watch_for") "a change you were watching for")
                (t "from a safety sensor"))
          summary))

(defun acute-task-head-note (kernel thought)
  "Task-head note for a responding thought whose operator turn was marked urgent.
Consumes any still-pending acute item for this turn once, and returns the same
line on every step of the thought."
  (when (and (equal "responding" (getf thought :origin))
             (getf thought :source-event-id)
             (getf thought :id))
    (let* ((key (format nil "turn:~a:thought:~a" (getf thought :source-event-id) (getf thought :id)))
           (row (sql-row (kernel-db kernel)
                         "SELECT via,thought_id FROM acute_items WHERE item_key=?1 LIMIT 1"
                         key)))
      (when row
        (destructuring-bind (via tid) row
          (declare (ignore tid))
          (when (equal via "pending")
            (append! kernel "acute.delivered" (obj "item_key" key "thought_id" (getf thought :id) "via" "task_head")))
          "Urgent — the operator marked this message urgent. Treat it as coming first.")))))

(pushnew 'acute-task-head-note *task-head-notes*)

(define-step-note acute-step-note (kernel thought-id name arguments prior result)
  (let* ((thought (thought-row kernel thought-id))
         (rows (and thought (sql-rows (kernel-db kernel)
                                      "SELECT item_key,source,summary FROM acute_items WHERE via='pending' AND audience=?1 ORDER BY raised_at LIMIT 3"
                                      (getf thought :audience)))))
    (when rows
      (dolist (r rows)
        (append! kernel "acute.delivered" (obj "item_key" (first r) "thought_id" thought-id "via" "step_note")))
      (format nil "~{~a~^~%~}" (mapcar (lambda (r) (%acute-line (second r) (third r))) rows)))))

(defun %acute-fallback (kernel item-key)
  "Start a noticing thought with ITEM-KEY at the head of its task, and mark it delivered first,
so a crash loses the thought and never repeats it."
  (let ((row (sql-row (kernel-db kernel) "SELECT source,audience,summary,prompt FROM acute_items WHERE item_key=?1 AND via='pending' LIMIT 1" item-key)))
    (when row
      (destructuring-bind (source audience summary prompt) row
        (let ((reason (format nil "~a~@[~%~%~a~]" (%acute-line source summary) prompt)))
          ;; Mark first, with thought 0, then the thought: never twice.
          (append! kernel "acute.delivered" (obj "item_key" item-key "thought_id" 0 "via" "fallback_thought"))
          (request-thought kernel "noticing" reason :audience audience))))))

(defun acute-end-of-thought-fallback (kernel thought)
  "Event-driven fallback when THOUGHT ends (thought.ended / thought.failed):
if any pending acute item for THOUGHT's audience was not delivered via step_note
(e.g. the thought ended without another tool call), promote it immediately to a
noticing thought unless another thought is running or the item already has its
own queued responding thought."
  (let ((audience (getf thought :audience)))
    (when (and audience (not (%running-thought kernel audience)))
      (dolist (r (sql-rows (kernel-db kernel)
                           "SELECT item_key FROM acute_items WHERE via='pending' AND audience=?1 ORDER BY raised_at LIMIT 5"
                           audience))
        (unless (%acute-queued-turn-thought-p kernel (first r))
          (%acute-fallback kernel (first r)))))))

(defun acute-sweep (kernel)
  "Periodic belt-and-suspenders sweep: items a running thought did not take up
(it ended without triggering the hook, or ran longer than *acute-longest-wait*)
start a thought of their own."
  (let ((long (iso8601 (- (now) *acute-longest-wait*))))
    (dolist (r (sql-rows (kernel-db kernel)
                         "SELECT item_key,audience,raised_at FROM acute_items WHERE via='pending' AND raised_at<=?1 ORDER BY raised_at LIMIT 5"
                         (iso8601 (- (now) *acute-fallback-after*))))
      (let ((key (first r)) (audience (second r)) (raised (third r)))
        (when (and (or (not (%running-thought kernel audience)) (string<= raised long))
                   (or (string<= raised long) (not (%acute-queued-turn-thought-p kernel key))))
          (%acute-fallback kernel key))))))
