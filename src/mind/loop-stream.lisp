(in-package #:pai-v3.mind)

;;; One-loop single System-2 stream (docs/design/one-loop.md, stage 3).
;;;
;;; STRICT BOUNDARY (Kimi's declarative-policy rule): zero domain knowledge —
;;; no room, chat, docket, concern, or mail branches.
;;;
;;; Design invariants (Aria, Angel, Kimi, 2026-12-05..06):
;;; 1. One active focus at a time, non-blocking: the loop never waits on a
;;;    model or tool call. Every active focus carries a monotonic GENERATION;
;;;    a late completion or attachment from a preempted focus is ignored.
;;; 2. Steering lands at step boundaries as a recorded step_note.
;;; 3. Preemption never kills a side-effecting tool midway: the loop requests
;;;    preemption, the running thought checks at its next step boundary, writes
;;;    a durable `thought.paused` bookmark to the ledger (surviving restarts),
;;;    parks cleanly, and wakes the loop to start the waiting replacement.
;;; 4. Bookmarks live in the ledger (`thought.paused` / `thought.resumed`) and
;;;    are indexed by inline projection `focus_bookmarks` (:version 1).

(define-event-type "thought.paused"
  :schema (("focus_id" :string)
           ("thought_id" :integer :optional)
           ("policy_ref" :string)
           ("resume_ref" :string :optional)
           ("intent" :string)
           ("partial_result" :string :optional)
           ("why" :string)
           ("generation" :integer)
           ("paused_at" :string)))

(define-event-type "thought.resumed"
  :schema (("focus_id" :string)
           ("outcome" :string)
           ("resumed_at" :string)))

(defun %reduce-focus-bookmarks (db event)
  (let ((p (event-payload event))
        (at (event-at event))
        (type (event-type event)))
    (flet ((f (k) (obj-get p k)))
      (cond
        ((string= type "thought.paused")
         (sql-exec db
                   "INSERT OR REPLACE INTO focus_bookmarks(focus_id,thought_id,policy_ref,resume_ref,intent,partial_result,why,generation,status,paused_at,updated_at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,'paused',?9,?10)"
                   (f "focus_id") (f "thought_id") (f "policy_ref") (f "resume_ref")
                   (f "intent") (f "partial_result") (f "why") (or (f "generation") 0)
                   (or (f "paused_at") at) at))
        ((string= type "thought.resumed")
         (sql-exec db
                   "UPDATE focus_bookmarks SET status=?2,updated_at=?3 WHERE focus_id=?1"
                   (f "focus_id") (or (f "outcome") "resumed") (or (f "resumed_at") at)))))))

(define-projection "focus_bookmarks"
  :kind :inline
  :version 1
  :consumes ("thought.paused" "thought.resumed")
  :tables ("CREATE TABLE IF NOT EXISTS focus_bookmarks (focus_id TEXT PRIMARY KEY, thought_id INTEGER, policy_ref TEXT NOT NULL, resume_ref TEXT, intent TEXT NOT NULL, partial_result TEXT, why TEXT NOT NULL, generation INTEGER NOT NULL, status TEXT NOT NULL, paused_at TEXT NOT NULL, updated_at TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS focus_bookmarks_status_idx ON focus_bookmarks(status,paused_at)")
  :entity (lambda (e) (obj-get (event-payload e) "focus_id"))
  :reduce #'%reduce-focus-bookmarks)

;;; Active stream state (bounded RAM scratch per agent)

(defstruct stream-focus
  (id "" :type string)
  (generation 0 :type integer)
  (policy-ref "" :type string)
  (candidate-id "" :type string)
  (resume-ref nil)
  (coalesce-key nil)
  (thought-id nil)
  (intent "" :type string)
  (priority 50 :type integer)
  (preemption-policy :allow)
  (state :running)                      ; :running | :preempting
  (started-at 0 :type integer)
  (context-built-at nil)
  (steer-notes nil)                     ; bounded queue of pending steer notes
  (preempt-reason nil)
  (preempt-requested-at nil)
  (pending-replacement nil))

(defparameter +stream-max-steer-notes+ 8)
(defparameter +stream-max-text-chars+ 500)

(defvar *stream-lock* (bt:make-lock "loop-stream"))
(defvar *stream-states* (make-hash-table :test #'equal)
  "Agent id -> plist (:active stream-focus-or-nil :generation int).")
(defvar *stream-wake-hook* nil
  "(lambda ()) or NIL: called when a focus completes or finishes preempting so the loop wakes immediately.")

(defun %trim-stream-text (text)
  (let ((s (if (stringp text) (string-trim '(#\Space #\Newline #\Tab #\Return) text) "")))
    (if (> (length s) +stream-max-text-chars+)
        (subseq s 0 +stream-max-text-chars+)
        s)))

(defun %stream-entry-locked (aid)
  (or (gethash aid *stream-states*)
      (setf (gethash aid *stream-states*) (list :active nil :generation 0))))

(defun stream-reset (kernel)
  "Clear in-memory active stream state for KERNEL (tests and clean resets)."
  (bt:with-lock-held (*stream-lock*)
    (remhash (kernel-agent-id kernel) *stream-states*)))

(defun stream-current (kernel)
  "Return the active stream-focus for KERNEL, or NIL when idle."
  (bt:with-lock-held (*stream-lock*)
    (getf (%stream-entry-locked (kernel-agent-id kernel)) :active)))

;;; Pure stream decision (zero domain knowledge, testable without threads)

(defun stream-decide (active candidate policy)
  "Decide what the single stream should do with winning CANDIDATE (under POLICY)
given ACTIVE stream-focus (or NIL when idle).
Returns one of: :start :keep :steer :preempt :defer :wait-preempt."
  (cond
    ((null candidate) :keep)
    ((null active) :start)
    ((eq (stream-focus-state active) :preempting) :wait-preempt)
    ((or (equal (stream-focus-candidate-id active) (focus-candidate-id candidate))
         (and (stream-focus-resume-ref active)
              (equal (stream-focus-resume-ref active) (focus-candidate-resume-ref candidate))))
     :keep)
    (t
     (let ((active-pri (stream-focus-priority active))
           (cand-pri (if policy (focus-policy-priority policy) 50))
           (ppol (stream-focus-preemption-policy active))
           (cint (focus-candidate-interruptibility candidate)))
       (cond
         ((<= cand-pri active-pri) :defer)
         ((eq ppol :forbid) :defer)
         ((or (eq ppol :steer-only) (eq cint :steer)) :steer)
         (t :preempt))))))

;;; Active focus lifecycle

(defun stream-start (kernel candidate policy &key thought-id intent (now (now)))
  "Start CANDIDATE as the active focus on KERNEL's single stream.
Increments generation so any stale callback from a prior focus is ignored."
  (let* ((aid (kernel-agent-id kernel))
         (focus
           (bt:with-lock-held (*stream-lock*)
             (let* ((entry (%stream-entry-locked aid))
                    (gen (incf (getf entry :generation)))
                    (fid (or (and (stringp (focus-candidate-resume-ref candidate))
                                  (plusp (length (focus-candidate-resume-ref candidate)))
                                  (focus-candidate-resume-ref candidate))
                             (format nil "focus:~d:~a" gen (focus-candidate-id candidate))))
                    (f (make-focus-for-stream fid gen candidate policy thought-id intent now)))
               (setf (getf entry :active) f)
               f))))
    focus))

(defun make-focus-for-stream (fid gen candidate policy thought-id intent now)
  (make-stream-focus
   :id fid
   :generation gen
   :policy-ref (focus-candidate-policy-ref candidate)
   :candidate-id (focus-candidate-id candidate)
   :resume-ref (focus-candidate-resume-ref candidate)
   :coalesce-key (focus-candidate-coalesce-key candidate)
   :thought-id thought-id
   :intent (%trim-stream-text (or intent (focus-candidate-id candidate)))
   :priority (if policy (focus-policy-priority policy) 50)
   :preemption-policy (if policy (focus-policy-preemption-policy policy) :allow)
   :state :running
   :started-at now
   :steer-notes nil))

(defun stream-attach-thought (kernel focus-id generation thought-id)
  "Bind THOUGHT-ID to the active focus only if FOCUS-ID and GENERATION still match."
  (when (and kernel (integerp thought-id))
    (bt:with-lock-held (*stream-lock*)
      (let ((active (getf (%stream-entry-locked (kernel-agent-id kernel)) :active)))
        (when (and active
                   (equal (stream-focus-id active) focus-id)
                   (= (stream-focus-generation active) generation))
          (setf (stream-focus-thought-id active) thought-id)
          t)))))

(defun stream-note-context-built (kernel thought-id &key (now (now)))
  "Record when THOUGHT-ID's context frame was built so watermark absorption
covers items already in view without absorbing lines that arrive later."
  (when (and kernel (integerp thought-id))
    (bt:with-lock-held (*stream-lock*)
      (let ((active (getf (%stream-entry-locked (kernel-agent-id kernel)) :active)))
        (when (and active (eql (stream-focus-thought-id active) thought-id))
          (setf (stream-focus-context-built-at active) now)
          t)))))

(defun stream-steer (kernel note &key generation)
  "Queue a step-boundary steer NOTE onto KERNEL's active focus.
Returns T if queued, NIL if idle or GENERATION does not match."
  (let ((clean (%trim-stream-text note)))
    (when (plusp (length clean))
      (bt:with-lock-held (*stream-lock*)
        (let ((active (getf (%stream-entry-locked (kernel-agent-id kernel)) :active)))
          (when (and active
                     (eq (stream-focus-state active) :running)
                     (or (null generation) (= generation (stream-focus-generation active))))
            (let ((next (append (stream-focus-steer-notes active) (list clean))))
              (setf (stream-focus-steer-notes active)
                    (if (> (length next) +stream-max-steer-notes+)
                        (last next +stream-max-steer-notes+)
                        next)))
            t))))))

(defun stream-pop-steer-notes (kernel thought-id)
  "Atomically drain pending steer notes for the active focus matching THOUGHT-ID."
  (when (and kernel (integerp thought-id))
    (bt:with-lock-held (*stream-lock*)
      (let ((active (getf (%stream-entry-locked (kernel-agent-id kernel)) :active)))
        (when (and active (eql (stream-focus-thought-id active) thought-id))
          (prog1 (stream-focus-steer-notes active)
            (setf (stream-focus-steer-notes active) nil)))))))

(defun stream-request-preempt (kernel reason &key replacement (now (now)))
  "Request safe preemption of the active focus at its next step boundary.
Never kills a running tool; returns the active focus's generation if marked, else NIL."
  (bt:with-lock-held (*stream-lock*)
    (let ((active (getf (%stream-entry-locked (kernel-agent-id kernel)) :active)))
      (when (and active (eq (stream-focus-state active) :running))
        (setf (stream-focus-state active) :preempting
              (stream-focus-preempt-reason active) (%trim-stream-text (or reason "preempted"))
              (stream-focus-preempt-requested-at active) now
              (stream-focus-pending-replacement active) replacement)
        (stream-focus-generation active)))))

(defun stream-preempt-pending-p (kernel thought-id)
  "Return the preemption reason string if THOUGHT-ID is the active focus and
preemption has been requested; NIL otherwise."
  (when (and kernel (integerp thought-id))
    (bt:with-lock-held (*stream-lock*)
      (let ((active (getf (%stream-entry-locked (kernel-agent-id kernel)) :active)))
        (when (and active
                   (eql (stream-focus-thought-id active) thought-id)
                   (eq (stream-focus-state active) :preempting))
          (or (stream-focus-preempt-reason active) "preempted"))))))

(defun stream-ack-preempt (kernel &key thought-id partial-result (now (now)))
  "Acknowledge safe preemption at a step boundary: record a durable
`thought.paused` bookmark in the ledger, release the active focus, and wake the
loop. Returns (values bookmark-obj pending-replacement)."
  (let ((released nil)
        (replacement nil))
    (bt:with-lock-held (*stream-lock*)
      (let* ((entry (%stream-entry-locked (kernel-agent-id kernel)))
             (active (getf entry :active)))
        (when (and active
                   (eq (stream-focus-state active) :preempting)
                   (or (null thought-id)
                       (eql (stream-focus-thought-id active) thought-id)))
          (setf released active
                replacement (stream-focus-pending-replacement active)
                (getf entry :active) nil))))
    (when released
      (let* ((paused-at (iso8601 now))
             (payload (obj "focus_id" (stream-focus-id released)
                           "policy_ref" (stream-focus-policy-ref released)
                           "intent" (stream-focus-intent released)
                           "why" (or (stream-focus-preempt-reason released) "preempted")
                           "generation" (stream-focus-generation released)
                           "paused_at" paused-at)))
        (when (integerp (stream-focus-thought-id released))
          (setf (gethash "thought_id" payload) (stream-focus-thought-id released)))
        (when (and (stringp (stream-focus-resume-ref released))
                   (plusp (length (stream-focus-resume-ref released))))
          (setf (gethash "resume_ref" payload) (stream-focus-resume-ref released)))
        (when (and (stringp partial-result) (plusp (length partial-result)))
          (setf (gethash "partial_result" payload) (%trim-stream-text partial-result)))
        (append! kernel "thought.paused" payload)
        (when *stream-wake-hook*
          (ignore-errors (funcall *stream-wake-hook*)))
        (values payload replacement)))))

(defun stream-complete (kernel &key focus-id thought-id generation)
  "Release the active focus when it completes normally.
Checks GENERATION (and FOCUS-ID or THOUGHT-ID) so a stale completion from a
preempted focus can never clear or corrupt the focus that replaced it."
  (let ((cleared nil)
        (settled-key nil)
        (watermark nil))
    (bt:with-lock-held (*stream-lock*)
      (let* ((entry (%stream-entry-locked (kernel-agent-id kernel)))
             (active (getf entry :active)))
        (when (and active
                   (or (null generation) (= generation (stream-focus-generation active)))
                   (or (and focus-id (equal focus-id (stream-focus-id active)))
                       (and thought-id (eql thought-id (stream-focus-thought-id active)))))
          (setf settled-key (stream-focus-coalesce-key active)
                watermark (or (stream-focus-context-built-at active)
                              (and (stream-focus-thought-id active)
                                   (stream-focus-started-at active)))
                (getf entry :active) nil
                cleared t))))
    (when (and cleared settled-key)
      (record-attention-settled kernel settled-key :watermark watermark))
    (when (and cleared *stream-wake-hook*)
      (ignore-errors (funcall *stream-wake-hook*)))
    cleared))

;;; Ledgered bookmark reads & resolution (indexed, bounded)

(defun stream-paused-bookmarks (kernel &key (limit 20))
  "Return paused focus bookmarks from the focus_bookmarks projection, oldest first."
  (let ((rows (sql-rows (kernel-db kernel)
                        "SELECT focus_id,thought_id,policy_ref,resume_ref,intent,partial_result,why,generation,paused_at FROM focus_bookmarks WHERE status='paused' ORDER BY paused_at ASC LIMIT ?1"
                        (max 1 (min 100 (or limit 20))))))
    (mapcar (lambda (r)
              (obj "focus_id" (nth 0 r)
                   "thought_id" (nth 1 r)
                   "policy_ref" (nth 2 r)
                   "resume_ref" (nth 3 r)
                   "intent" (nth 4 r)
                   "partial_result" (nth 5 r)
                   "why" (nth 6 r)
                   "generation" (nth 7 r)
                   "paused_at" (nth 8 r)))
            rows)))

(defun stream-mark-bookmark-resumed (kernel focus-id &key (outcome "resumed") (now (now)))
  "Record `thought.resumed` in the ledger so FOCUS-ID leaves the paused bookmark list."
  (when (and kernel (stringp focus-id) (plusp (length focus-id)))
    (append! kernel "thought.resumed"
             (obj "focus_id" focus-id
                  "outcome" (or outcome "resumed")
                  "resumed_at" (iso8601 now)))))

;;; Wire thought.lisp step-boundary hooks (no-op unless a focus is active on the stream)

(setf *stream-preempt-check-hook*
      (lambda (kernel thought)
        (let* ((tid (getf thought :id))
               (why (stream-preempt-pending-p kernel tid)))
          (when why
            (stream-ack-preempt kernel :thought-id tid)
            why))))

(setf *stream-steer-notes-hook*
      (lambda (kernel thought)
        (stream-pop-steer-notes kernel (getf thought :id))))

(setf *stream-concluded-hook*
      (lambda (kernel thought type)
        (declare (ignore type))
        (stream-complete kernel :thought-id (getf thought :id))))

(setf *stream-context-built-hook*
      (lambda (kernel thought)
        (stream-note-context-built kernel (getf thought :id))))
