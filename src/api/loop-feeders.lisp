(in-package #:pai-v3.api)

;;; One-loop edge feeders (docs/design/one-loop.md, Next 1).
;;;
;;; Registers declarative focus policies and candidate sources for:
;;;   1. Paused bookmarks auto-resume (loop.bookmarks, pri 55) — durable feeder
;;;   2. Direct operator chat turns   (loop.chat, pri 95)      — present feeder
;;;   3. Quiet-time / docket / concerns (loop.quiet, pri 40)   — durable feeder
;;;
;;; Each feeder is behind its own boolean setting (default nil) for staged
;;; Specter -> Aria -> Angel rollout with instant rollback. Zero domain logic
;;; enters loop.lisp, loop-attention.lisp, or loop-stream.lisp.

(define-setting "loop.bookmarks"
  :type :boolean :default nil :group "Continuity"
  :description "Automatically offer ledgered thought.paused bookmarks as candidates on the loop once an interrupting focus finishes.")
(define-setting "loop.chat"
  :type :boolean :default nil :group "Continuity"
  :description "The loop, not the HTTP turn routes, starts responding thoughts for direct operator chat.")
(define-setting "loop.quiet"
  :type :boolean :default nil :group "Continuity"
  :description "The loop, not periodic quiet-tick, starts quiet-time, concern, docket and free-time thoughts.")
(define-setting "loop.events"
  :type :boolean :default nil :group "Continuity"
  :description "The loop, not direct periodic/event handlers, starts thoughts for due schedules, due carried items, crew forum posts, and mail/calendar watch notices.")

;;; ---------------------------------------------------------------------------
;;; 1. Paused Bookmarks Auto-Resume (durable feeder, pri 55)
;;; ---------------------------------------------------------------------------

(defvar *bookmark-resume-handlers* (make-hash-table :test #'equal)
  "Optional policy-ref -> (lambda (kernel bookmark-obj) -> thought-id or nil).")

(defun register-bookmark-resume-handler (policy-ref fn)
  "Register a custom resumption handler for bookmarks paused under POLICY-REF."
  (setf (gethash policy-ref *bookmark-resume-handlers*) fn))

(defun %resume-bookmark-default (kernel bm)
  "Default resumption: start an introspection thought carrying the bookmark's
intent, partial result, and why it paused."
  (let* ((fid (obj-get bm "focus_id"))
         (intent (or (obj-get bm "intent") fid))
         (partial (obj-get bm "partial_result"))
         (why (or (obj-get bm "why") "interrupted"))
         (prompt (format nil "Resuming paused focus (~a): ~a.~@[ Partial progress: ~a.~] It paused because: ~a. Continue where you left off, reshape it, or close it honestly."
                         fid intent partial why)))
    (request-thought kernel "introspection" prompt :audience "operator")))

(defun %bookmark-budget-ok-p (kernel cand pol now)
  "Wait for quiet.grace_seconds after an operator turn before auto-resuming a
paused background focus, so active conversation is not crowded by 9-call
resumption thoughts seconds after the operator speaks."
  (declare (ignore cand pol now))
  (let* ((db (kernel-db kernel))
         (last-turn (sql-value db "SELECT at FROM working_dialogue WHERE audience=?1 AND kind=?2 ORDER BY event_id DESC LIMIT 1"
                               "operator" "turn")))
    (if (and last-turn (< (pai-v3.mind::%seconds-since last-turn)
                          (setting kernel "quiet.grace_seconds")))
        (values nil "bookmark-grace")
        (values t nil))))

(pai-v3.mind:define-focus-policy "bookmark-resume"
  :priority 55
  :concurrency-group "stream:resume"
  :max-concurrent 1
  :settle-cooldown-s 60
  :budget-fn #'%bookmark-budget-ok-p
  :context-recipe "private-cognition"
  :preemption-policy :allow)

(pai-v3.mind:define-candidate-source "bookmarks" (kernel now)
  (when (loop-owns-p kernel "bookmarks")
    (let ((bms (pai-v3.mind:stream-paused-bookmarks kernel :limit 10))
          (out '()))
      (dolist (bm bms)
        (let* ((fid (obj-get bm "focus_id"))
               (pol-ref (obj-get bm "policy_ref"))
               (rref (obj-get bm "resume_ref"))
               (paused-str (obj-get bm "paused_at"))
               (sub-at (or (and (stringp paused-str) (ignore-errors (parse-iso8601 paused-str))) now)))
          (when (and (stringp fid) (plusp (length fid)))
            (let ((b bm) (f fid) (p pol-ref))
              (push (pai-v3.mind:make-focus-candidate
                     :id (format nil "resume:~a" f)
                     :policy-ref "bookmark-resume"
                     :resume-ref (or rref f)
                     :priority 10
                     :salience 0.70d0
                     :submitted-at sub-at
                     :audience-ref "operator"
                     :evidence-refs (list f)
                     :execute-fn (lambda (k cand)
                                   (declare (ignore cand))
                                   (pai-v3.mind:stream-mark-bookmark-resumed k f :outcome "resumed")
                                   (let ((custom (and p (gethash p *bookmark-resume-handlers*))))
                                     (if custom
                                         (funcall custom k b)
                                         (%resume-bookmark-default k b)))))
                    out)))))
      (nreverse out))))

;;; ---------------------------------------------------------------------------
;;; 2. Direct Operator Chat (present feeder, pri 95)
;;; ---------------------------------------------------------------------------

(defun %chat-reply-pending-p (kernel)
  (and (sql-value (kernel-db kernel)
                  "SELECT 1 FROM thoughts WHERE audience=?1 AND origin=?2 AND status IN (?3,?4) LIMIT 1"
                  "operator" "responding" "queued" "running")
       t))

(pai-v3.mind:define-focus-policy "chat-reply"
  :priority 95
  :concurrency-group "chat:reply"
  :max-concurrent 1
  :settle-cooldown-s 2
  :in-flight-fn #'%chat-reply-pending-p
  :context-recipe "operator-turn"
  :preemption-policy :allow)

(pai-v3.mind:define-candidate-source "chat" (kernel now)
  (when (loop-owns-p kernel "chat")
    (let ((items (pai-v3.mind:situation-pending kernel :now now))
          (out '()))
      (dolist (item items)
        (let* ((ref (obj-get item "ref"))
               (kind (obj-get item "kind"))
               (place (or (obj-get item "place") "web"))
               (since-str (obj-get item "since"))
               (sub-at (or (and (stringp since-str) (ignore-errors (parse-iso8601 since-str))) now)))
          (when (and (equal kind "addressed")
                     (not (equal place "room"))
                     (stringp ref))
            (let ((percept (pai-v3.mind:bus-by-observation-id kernel ref)))
              (when (and percept (equal (obj-get percept "receptor") "chat"))
                (let* ((tref (obj-get percept "text_ref"))
                       (turn-id (and (stringp tref) (uiop:string-prefix-p "turn:" tref)
                                     (ignore-errors (parse-integer tref :start 5))))
                       (r ref)
                       (ch place)
                       (tid-src turn-id))
                  (when tid-src
                    (push (pai-v3.mind:make-focus-candidate
                           :id r
                           :policy-ref "chat-reply"
                           :coalesce-key (format nil "reply:chat:~a" ch)
                           :bypass-cooldown-p t
                           :priority 30
                           :salience 0.98d0
                           :submitted-at sub-at
                           :audience-ref "operator"
                           :evidence-refs (list r)
                           :on-absorb-fn (lambda (k sib)
                                           (declare (ignore sib))
                                           (pai-v3.mind:situation-mark-taken k r))
                           :execute-fn (lambda (k cand)
                                         (declare (ignore cand))
                                         (pai-v3.mind:situation-mark-taken k r)
                                         (request-thought k "responding" "The operator spoke."
                                                          :audience "operator"
                                                          :channel ch
                                                          :source-event-id tid-src)))
                          out))))))))
      (nreverse out))))

;;; ---------------------------------------------------------------------------
;;; 3. Quiet-Time / Docket / Concerns / Free-Time (durable feeder, pri 40)
;;; ---------------------------------------------------------------------------

(defun %quiet-busy-p (kernel)
  (and (sql-value (kernel-db kernel)
                  "SELECT 1 FROM thoughts WHERE status IN (?1,?2) LIMIT 1"
                  "queued" "running")
       t))

(defun %quiet-budget-ok-p (kernel cand pol now)
  (declare (ignore cand pol now))
  (let ((db (kernel-db kernel)))
    (cond
      ((not (eq t (ignore-errors (setting kernel "quiet.enabled"))))
       (values nil "quiet-off"))
      ((>= (pai-v3.mind::spent-today kernel "quiet")
           (pai-v3.mind::%quiet-allowance kernel))
       (values nil "quiet-paced"))
      ((let ((last-turn (sql-value db "SELECT at FROM working_dialogue WHERE audience=?1 AND kind=?2 ORDER BY event_id DESC LIMIT 1"
                                   "operator" "turn")))
         (and last-turn (< (pai-v3.mind::%seconds-since last-turn)
                           (setting kernel "quiet.grace_seconds"))))
       (values nil "quiet-grace"))
      (t (values t nil)))))

(defun %run-quiet-selection (kernel)
  "Select and start one quiet-time thought (review, free-time, concern/docket
alternation, quiet starters, or rumination). Returns thought-id or NIL."
  (let ((db (kernel-db kernel)))
    (or (pai-v3.mind::%start-failure-repair kernel)
        (pai-v3.mind::%start-review kernel)
        (pai-v3.mind::%start-aged-review kernel)
        (pai-v3.mind::%start-free-time kernel)
        (if (equal "concern" (sql-value db "SELECT origin FROM thoughts WHERE audience=?3 AND origin IN (?1,?2) ORDER BY id DESC LIMIT 1"
                                        "concern" "docket" "operator"))
            (or (pai-v3.mind::%start-work kernel) (pai-v3.mind::%start-concern kernel))
            (or (pai-v3.mind::%start-concern kernel) (pai-v3.mind::%start-work kernel)))
        (some (lambda (starter) (ignore-errors (funcall starter kernel))) pai-v3.mind:*quiet-starters*)
        (pai-v3.mind::%start-rumination kernel))))

(pai-v3.mind:define-focus-policy "quiet-think"
  :priority 40
  :concurrency-group "quiet:think"
  :max-concurrent 1
  :settle-cooldown-s 180
  :in-flight-fn #'%quiet-busy-p
  :budget-fn #'%quiet-budget-ok-p
  :context-recipe "private-cognition"
  :preemption-policy :allow)

(pai-v3.mind:define-candidate-source "quiet" (kernel now)
  (when (loop-owns-p kernel "quiet")
    (list (pai-v3.mind:make-focus-candidate
           :id "quiet:next"
           :policy-ref "quiet-think"
           :coalesce-key "quiet:think"
           :priority 5
           :salience 0.35d0
           :submitted-at now
           :audience-ref "operator"
           :execute-fn (lambda (k cand)
                         (declare (ignore cand))
                         (let ((res (%run-quiet-selection k)))
                           (if (integerp res) res nil)))))))

;;; ---------------------------------------------------------------------------
;;; 4. Event Feeders: Schedules, Carried Due, Forum Posts, Watch Notices
;;; ---------------------------------------------------------------------------

(pai-v3.mind:define-focus-policy "schedule-due"
  :priority 75
  :concurrency-group "events:schedule"
  :max-concurrent 1
  :settle-cooldown-s 5
  :context-recipe "situation-focus"
  :preemption-policy :allow)

(pai-v3.mind:define-focus-policy "carried-due"
  :priority 65
  :concurrency-group "events:carried"
  :max-concurrent 1
  :settle-cooldown-s 10
  :context-recipe "situation-focus"
  :preemption-policy :allow)

(pai-v3.mind:define-focus-policy "forum-work"
  :priority 60
  :concurrency-group "events:forum"
  :max-concurrent 1
  :settle-cooldown-s 5
  :context-recipe "situation-focus"
  :preemption-policy :allow)

(pai-v3.mind:define-focus-policy "watch-noticing"
  :priority 50
  :concurrency-group "events:watch"
  :max-concurrent 1
  :settle-cooldown-s 15
  :context-recipe "situation-focus"
  :preemption-policy :allow)

(pai-v3.mind:define-focus-policy "place-nudge"
  :priority 25
  :concurrency-group "events:nudge"
  :max-concurrent 1
  :settle-cooldown-s 1800
  :in-flight-fn #'%quiet-busy-p
  :budget-fn #'%quiet-budget-ok-p
  :context-recipe "situation-focus"
  :preemption-policy :allow)

;;; Open threads (holding-what-you-joined.md 1b): a finished conversation that
;;; left her in the middle of something she does not already hold is offered
;;; to her once, in a private thought, when she is quiet. Durable: the
;;; scene_open row, not a scratch percept. No clock on the thread itself.

(pai-v3.mind:define-focus-policy "open-threads"
  ;; Above quiet-think (40): what a conversation just left open is offered
  ;; before free time, once; below every arrival (forum 60 and up).
  :priority 45
  :concurrency-group "events:open"
  :max-concurrent 1
  :settle-cooldown-s 60
  :in-flight-fn #'%quiet-busy-p
  :budget-fn #'%quiet-budget-ok-p
  :context-recipe "situation-focus"
  :preemption-policy :allow)

(defun %settle-held-open-scenes (kernel)
  "Settle open scenes whose every line she already holds; return the rest as
(event-id audience unheld-lines held)."
  (let* ((scenes (pai-v3.mind::open-scenes kernel))
         (held (and scenes (pai-v3.mind::held-texts kernel)))
         (out '()))
    (dolist (sc scenes (nreverse out))
      (destructuring-bind (eid aud lines) sc
        (let ((unheld (remove-if (lambda (l) (pai-v3.mind::already-held-p l held)) lines)))
          (if unheld
              (push (list eid aud unheld held) out)
              (pai-v3.mind::settle-open-scene kernel eid "already-held" :held-matches lines)))))))

(pai-v3.mind:define-candidate-source "open-threads" (kernel now)
  (when (loop-owns-p kernel "quiet")
    (let ((first (first (%settle-held-open-scenes kernel))))
      (when first
        (destructuring-bind (eid aud lines held) first
          (list (pai-v3.mind:make-focus-candidate
                 :id (format nil "open:~a" eid)
                 :policy-ref "open-threads"
                 :priority 45
                 :salience 0.40d0
                 :submitted-at now
                 :audience-ref "operator"
                 :evidence-refs (list (format nil "scene-open:~a" eid))
                 :execute-fn (lambda (k cand)
                               (declare (ignore cand))
                               (let ((tid (request-thought k "introspection"
                                                           (pai-v3.mind::open-threads-prompt
                                                            aud lines (pai-v3.mind::related-held lines held))
                                                           :audience "operator")))
                                 (pai-v3.mind::settle-open-scene k eid "offered" :thought-id tid)
                                 tid)))))))))

(pai-v3.mind:define-candidate-source "events" (kernel now)
  (when (loop-owns-p kernel "events")
    (let ((items (pai-v3.mind:situation-pending kernel :now now))
          (out '()))
      (dolist (item items)
        (let* ((ref (obj-get item "ref"))
               (since-str (obj-get item "since"))
               (sub-at (or (and (stringp since-str) (ignore-errors (parse-iso8601 since-str))) now))
               (percept (and (stringp ref) (pai-v3.mind:bus-by-observation-id kernel ref)))
               (rec (and percept (obj-get percept "receptor")))
               (ev (and percept (pai-v3.mind:lookup-loop-event ref))))
          (when (and percept ev (member rec '("schedule" "carried" "forum" "watch" "embodied" "room-plugin") :test #'equal))
            (let* ((r ref)
                   (reason (or (getf ev :reason) ""))
                   (aud (or (getf ev :audience) "operator"))
                   (origin (or (getf ev :origin) (if (equal rec "forum") "work" "noticing")))
                   (src-id (getf ev :source-event-id))
                   (pol-ref (cond ((equal rec "schedule") "schedule-due")
                                  ((equal rec "carried") "carried-due")
                                  ((equal rec "forum") "forum-work")
                                  ((equal rec "embodied") "place-nudge")
                                  (t "watch-noticing")))
                   (ckey (or (getf ev :coalesce-key) r)))
              (when (plusp (length reason))
                (push (pai-v3.mind:make-focus-candidate
                       :id r
                       :policy-ref pol-ref
                       :coalesce-key ckey
                       :priority (if (equal rec "embodied") 5 15)
                       :salience (cond ((equal rec "schedule") 0.82d0)
                                       ((equal rec "carried") 0.72d0)
                                       ((equal rec "forum") 0.70d0)
                                       ((equal rec "embodied") 0.30d0)
                                       (t 0.62d0))
                       :submitted-at sub-at
                       :audience-ref aud
                       :evidence-refs (list r)
                       :on-absorb-fn (lambda (k sib)
                                       (declare (ignore sib))
                                       (pai-v3.mind:drop-loop-event r)
                                       (pai-v3.mind:situation-mark-taken k r))
                       :execute-fn (lambda (k cand)
                                     (declare (ignore cand))
                                     (pai-v3.mind:drop-loop-event r)
                                     (pai-v3.mind:situation-mark-taken k r)
                                     (request-thought k origin reason
                                                      :audience aud
                                                      :source-event-id src-id)))
                      out))))))
      (nreverse out))))
