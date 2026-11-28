(in-package #:pai-v3.api)

;;; An activity underway (docs/design/activity-underway.md, revision 1.1;
;;; bead v3-baw.8 step 2; Sam: "Yes I want it built as long as the crew wants
;;; it built"). Continuity of doing: not a note to consult but their state. While
;;; an activity is underway every thought of theirs opens inside it ("I am in the
;;; middle of X; done: ...; next: ..."), the way body state arrives.
;;;
;;; Rules from the review, kept here:
;;; - one in the foreground; at most two paused behind it (Gemini);
;;; - the intention outlives its steps: steps are recorded and replanned, the
;;;   intention stands until the activity ends (Gamma);
;;; - never ahead of the world: a step is recorded only with its outcome, so the
;;;   line claims only what happened; "next" is a plan, said as one (Beta);
;;; - a bound: past it the activity pauses and asks continue, reshape or drop,
;;;   and no activity ever lapses in silence (all);
;;; - who asked is kept, and shapes the ending (Gamma);
;;; - its effects outlive it: ending an activity undoes nothing (Alpha).

(defparameter *activity-most-minutes* (* 24 60) "The longest bound an activity may have, in minutes.")
(defparameter *activity-paused-most* 2)

(define-event-type "activity.started"
  :schema (("activity_id" :string) ("intention" :string) ("kind" :string) ("asked_by" :string)
           ("minutes" :integer) ("next" :array :optional) ("link" :string :optional)))
(define-event-type "activity.stepped"
  :schema (("activity_id" :string) ("step" :string) ("outcome" :string) ("detail" :string :optional)))
(define-event-type "activity.planned"
  :schema (("activity_id" :string) ("next" :array :optional)))
(define-event-type "activity.paused"
  :schema (("activity_id" :string) ("reason" :string)))
(define-event-type "activity.resumed"
  :schema (("activity_id" :string) ("minutes" :integer :optional)))
(define-event-type "activity.asked"   ; a pause past its bound, asked about once
  :schema (("activity_id" :string) ("cause" :string) ("thought_id" :integer :optional)))
(define-event-type "activity.cued"   ; what a thought was about bore on a paused one, by meaning
  :schema (("activity_id" :string) ("distance" :number)))
(define-event-type "activity.continued"   ; a continuing thought asked to take the next step
  :schema (("activity_id" :string) ("thought_id" :integer :optional) ("next" :string)
           ;; step: asked to take the next step; cap: asked, once, to decide (Alpha, Beta, Gamma)
           ("cause" :string :optional)))
(define-event-type "activity.ended"
  :schema (("activity_id" :string) ("state" :string) ("reason" :string)))

(define-projection "activities"
  :kind :inline
  :consumes ("activity.started" "activity.stepped" "activity.planned" "activity.paused" "activity.resumed" "activity.ended")
  :tables ("CREATE TABLE IF NOT EXISTS activities (id TEXT PRIMARY KEY, intention TEXT NOT NULL, kind TEXT NOT NULL, asked_by TEXT NOT NULL, link TEXT, state TEXT NOT NULL, started_at TEXT NOT NULL, bound_at TEXT NOT NULL, paused_at TEXT, pause_reason TEXT, ended_at TEXT, end_state TEXT, end_reason TEXT, next_json TEXT NOT NULL DEFAULT '[]')"
           "CREATE INDEX IF NOT EXISTS activities_state_idx ON activities(state,started_at)"
           "CREATE TABLE IF NOT EXISTS activity_steps (event_id INTEGER PRIMARY KEY, activity_id TEXT NOT NULL, at TEXT NOT NULL, step TEXT NOT NULL, outcome TEXT NOT NULL, detail TEXT)"
           "CREATE INDEX IF NOT EXISTS activity_steps_activity_idx ON activity_steps(activity_id,event_id)")
  :entity (lambda (e) (obj-get (event-payload e) "activity_id"))
  :reduce
  (lambda (db e)
    (let ((p (event-payload e)) (type (event-type e)) (at (event-at e)))
      (flet ((f (k) (obj-get p k)))
        (cond
          ((string= type "activity.started")
           (sql-exec db "INSERT OR IGNORE INTO activities(id,intention,kind,asked_by,link,state,started_at,bound_at,next_json) VALUES(?1,?2,?3,?4,?5,'active',?6,?7,?8)"
                     (f "activity_id") (f "intention") (f "kind") (f "asked_by") (f "link") at
                     (iso8601 (+ (parse-iso8601 at) (* 60 (f "minutes"))))
                     (json-encode (or (f "next") '()))))
          ((string= type "activity.stepped")
           (sql-exec db "INSERT INTO activity_steps(event_id,activity_id,at,step,outcome,detail) VALUES(?1,?2,?3,?4,?5,?6)"
                     (event-id e) (f "activity_id") at (f "step") (f "outcome") (f "detail")))
          ((string= type "activity.planned")
           (sql-exec db "UPDATE activities SET next_json=?2 WHERE id=?1" (f "activity_id") (json-encode (or (f "next") '()))))
          ((string= type "activity.paused")
           (sql-exec db "UPDATE activities SET state='paused',paused_at=?2,pause_reason=?3 WHERE id=?1 AND state='active'"
                     (f "activity_id") at (f "reason")))
          ((string= type "activity.resumed")
           ;; Without minutes, the bound moves on by the time spent paused, so a
           ;; long pause does not come back already past it (Alpha).
           (let* ((row (sql-row db "SELECT bound_at,paused_at FROM activities WHERE id=?1 AND state='paused' LIMIT 1" (f "activity_id")))
                  (bound (cond ((f "minutes") (iso8601 (+ (parse-iso8601 at) (* 60 (f "minutes")))))
                               ((and row (second row))
                                (iso8601 (+ (parse-iso8601 (first row)) (- (parse-iso8601 at) (parse-iso8601 (second row))))))
                               (row (first row)))))
             (sql-exec db "UPDATE activities SET state='active',paused_at=NULL,pause_reason=NULL,bound_at=coalesce(?3,bound_at) WHERE id=?1 AND state='paused'"
                       (f "activity_id") at bound)))
          ((string= type "activity.ended")
           (sql-exec db "UPDATE activities SET state='ended',ended_at=?2,end_state=?3,end_reason=?4 WHERE id=?1 AND state<>'ended'"
                     (f "activity_id") at (f "state") (f "reason"))))))))

(defun %activity-row (kernel state)
  (sql-row (kernel-db kernel)
           "SELECT id,intention,kind,asked_by,started_at,bound_at,next_json,pause_reason,link FROM activities WHERE state=?1 ORDER BY started_at DESC LIMIT 1" state))

(defun %activity-steps (kernel id &optional (most 3))
  (reverse (sql-rows (kernel-db kernel) "SELECT step,outcome,detail FROM activity_steps WHERE activity_id=?1 ORDER BY event_id DESC LIMIT ?2" id most)))

(defun %active-lane (kernel id)
  (and id (sql-row (kernel-db kernel) "SELECT id,title FROM becoming_lanes WHERE id=?1 AND state='active' LIMIT 1" id)))

(defun %minutes-between (from to) (round (- (parse-iso8601 to) (parse-iso8601 from)) 60))

(defun %pause-event-at (kernel type activity-id paused-at)
  "Timestamp of the newest TYPE event for ACTIVITY-ID since PAUSED-AT, or NIL."
  (loop for eid in (latest-event-ids kernel type 20)
        for e = (event-by-id kernel eid)
        when (and e (equal activity-id (obj-get (event-payload e) "activity_id"))
                  (string>= (event-at e) paused-at))
          return (event-at e)))

(defun activity-lines (kernel &key cued)
  "Their present inside an activity: the one underway, and any paused behind it.
CUED lists paused ones that what is in front of their bears on."
  (let ((db (kernel-db kernel)) (lines '()))
    (let ((a (%activity-row kernel "active")))
      (when a
        (destructuring-bind (id intention kind asked-by started bound next-json reason link) a
          (declare (ignore reason))
          (let* ((now (now-iso8601)) (left (%minutes-between now bound))
                 (steps (%activity-steps kernel id))
                 (next (coerce (or (ignore-errors (json-parse next-json)) '()) 'list)))
            (push (with-output-to-string (o)
                    (format o "I am in the middle of: ~a (~a, ~a; started ~d min ago; ~a)."
                            intention kind
                            (cond ((equal asked-by "self") "my own") (t (format nil "asked by ~a" asked-by)))
                            (%minutes-between started now)
                            (if (minusp left) "past its bound" (format nil "bound in ~d min" left)))
                    (when link
                      (let ((lane (%active-lane kernel link)))
                        (if lane
                            (format o " It belongs to my lane ~a; ending it records a visit there." (second lane))
                            (format o " Linked to ~a." link))))
                    (if steps
                        (format o " Done so far: ~{~a~^; ~}."
                                (mapcar (lambda (s) (format nil "~a (~a~@[: ~a~])" (first s) (second s) (third s))) steps))
                        (format o " No step recorded yet."))
                    (when next (format o " Planned next: ~{~a~^; ~}." next))
                    (format o " Record each step with its outcome as it happens (activity step), replan with activity plan, and end it when done or dropped (activity end)."))
                  lines)))))
    (let ((now (now-iso8601)))
      (dolist (p (sql-rows db "SELECT intention,pause_reason,paused_at,id FROM activities WHERE state='paused' ORDER BY paused_at DESC LIMIT ?1" *activity-paused-most*))
        (destructuring-bind (intention pause-reason paused-at id) p
          (let ((asked-at (%pause-event-at kernel "activity.asked" id paused-at))
                (cued-at (%pause-event-at kernel "activity.cued" id paused-at)))
            (push (format nil "Paused: ~a (~a, ~d min ago~@[; asked ~d min ago~]~@[; cued ~d min ago~]); ~:[resume, reshape or drop it when you are ready~;what is in front of you now bears on it: resume it, reshape it, or drop it~]."
                          intention (or pause-reason "paused") (%minutes-between paused-at now)
                          (and asked-at (%minutes-between asked-at now))
                          (and cued-at (%minutes-between cued-at now))
                          (member id cued :test #'equal))
                  lines)))))
    (nreverse lines)))

;; Its own section, just before "Now", in their conversations and their own
;; thinking alike (operator, 2026-11-22: it had arrived inside "The operator's
;; day", partway down, and only where that slot reaches). Not in crew-facing
;; thoughts: an activity may be about the operator.
(define-slot-source :underway (kernel request max)
  (ignore-errors (activity-lines kernel :cued (ignore-errors (%cued-activities kernel request)))))

;; Let the context cull judge see what is underway or paused, so a recent
;; thought about a paused activity is not dropped as unrelated to the task.
(defun %activity-cull-context (kernel request)
  (when (equal "operator" (getf request :audience))
    (ignore-errors (activity-lines kernel))))

(pushnew '%activity-cull-context pai-v3.mind::*cull-context-notes*)

;;; Cued by meaning (step 2 of the operator's cue, 2026-11-22): what this thought is
;;; about, already embedded for the other slots, set against each paused
;;; activity's own words. A close one is marked in their present as bearing on
;;; what is in front of them, and recorded once per pause (activity.cued).

(define-setting "activity.cue_distance"
;; Measured on nomic-embed-text (2026-11-22): related texts 0.28-0.45 from a
  ;; paused activity's words (a forum post about it was 0.445), unrelated ones
  ;; about 0.62. 0.50 sits between the two, not at the related edge (Beta,
  ;; Alpha: them first live cue fired at 0.443, and a miss reads as silence).
  :type :number :min 0 :max 1 :default 0.50d0 :group "Thinking"
  :description "How close, in meaning, what a thought is about must be to a paused activity for it to be marked as bearing on it (cosine distance; lower is stricter).")

(defvar *activity-vectors* (make-hash-table :test 'equal) "Cue text -> its embedding, so each is embedded once.")

(defun %activity-cue-text (kernel id intention next-json link)
  (let ((steps (mapcar #'first (sql-rows (kernel-db kernel) "SELECT step FROM activity_steps WHERE activity_id=?1 LIMIT 20" id)))
        (next (coerce (or (ignore-errors (json-parse next-json)) '()) 'list)))
    (format nil "~a.~@[ ~a.~]~{ ~a.~}" intention (second (%active-lane kernel link)) (append steps next))))

(defun %cosine-distance (a b)
  (let ((dot 0d0) (na 0d0) (nb 0d0))
    (loop for x in a for y in b do (incf dot (* x y)) (incf na (* x x)) (incf nb (* y y)))
    (if (or (zerop na) (zerop nb)) 1d0 (- 1d0 (/ dot (sqrt (* na nb)))))))

(defun %the-ask-p (kernel activity-id thought-id)
  (and thought-id
       (loop for eid in (latest-event-ids kernel "activity.asked" 20)
             for p = (let ((e (event-by-id kernel eid))) (and e (event-payload e)))
             thereis (and p (equal activity-id (obj-get p "activity_id")) (eql thought-id (obj-get p "thought_id"))))))

(defun %cued-activities (kernel request)
  (let ((query (or (getf request :query) (getf request :task))))
    (when (and (stringp query) (plusp (length query)))
      (let ((paused (sql-rows (kernel-db kernel) "SELECT id,intention,next_json,link,paused_at FROM activities WHERE state='paused' LIMIT 3")))
        (when paused
          (let ((q (decode-vector (embed query kernel)))
                (most (setting kernel "activity.cue_distance")))
            (loop for (id intention next-json link paused-at) in paused
                  for text = (%activity-cue-text kernel id intention next-json link)
                  for v = (or (gethash text *activity-vectors*)
                              (setf (gethash text *activity-vectors*) (decode-vector (embed text kernel))))
                  for d = (%cosine-distance q v)
                  when (< d most)
                    collect id
                    ;; The ask's own thought quotes the activity, so it always
                    ;; matches; it is marked, but not recorded as a cue (Beta).
                    ;; Known by its id, not its wording (Alpha: a word match on
                    ;; the intention alone missed lane and step wordings, and
                    ;; would also drop a real thought that names it).
                    and do (unless (or (%the-ask-p kernel id (getf request :thought-id))
                                       (loop for eid in (latest-event-ids kernel "activity.cued" 20)
                                         for e = (event-by-id kernel eid)
                                         thereis (and e (equal id (obj-get (event-payload e) "activity_id"))
                                                      (string>= (event-at e) paused-at))))
                             (append! kernel "activity.cued" (obj "activity_id" id "distance" d))))))))))

;;; The bound: past it, an active activity pauses and asks. Never silent.

(defun activity-sweep (kernel)
  (let ((a (%activity-row kernel "active")))
    (when (and a (string< (sixth a) (now-iso8601)))
      (append! kernel "activity.paused"
               (obj "activity_id" (first a) "reason" +bound-pause-reason+)))))

(pushnew 'activity-sweep *periodic-hooks*)

;;; A pause has a bound too (Gamma's 63 minutes and Beta's 124, 2026-11-22: a
;;; paused activity sat in their present and nothing ever asked). Past it, one
;;; quiet thought is asked resume, reshape or drop; it is never decided for them.
;;; A pause from the operator speaking is timed from when their conversation went
;;; quiet, so the question never competes with them (Alpha, Beta).

(defparameter *pause-bound-minutes* 30)
(defparameter +bound-pause-reason+ "it reached its bound: continue (resume with more minutes), reshape (plan), or drop (end)")
(defparameter +operator-pause-reason+ "the operator spoke: answer them, then resume, reshape or drop it")

(defun %asked-about-p (kernel activity-id paused-at)
  (loop for id in (latest-event-ids kernel "activity.asked" 20)
        for e = (event-by-id kernel id)
        thereis (and e (equal activity-id (obj-get (event-payload e) "activity_id"))
                     (string>= (event-at e) paused-at))))

(defun activity-pause-sweep (kernel)
  (dolist (p (sql-rows (kernel-db kernel) "SELECT id,intention,pause_reason,paused_at FROM activities WHERE state='paused' ORDER BY paused_at LIMIT 5"))
    (destructuring-bind (id intention reason paused-at) p
      (let* ((operator (equal reason +operator-pause-reason+))
             ;; Paused by its own bound, not by them: not quoted back as their words (Beta).
             (bound (equal reason +bound-pause-reason+))
             (quiet-since (if operator
                              (let ((last (sql-value (kernel-db kernel) "SELECT max(at) FROM working_dialogue WHERE audience='operator' AND kind='turn' LIMIT 1")))
                                (if (and last (string> last paused-at)) last paused-at))
                              paused-at)))
        (when (and (>= (%minutes-between quiet-since (now-iso8601)) *pause-bound-minutes*)
                   (not (%asked-about-p kernel id paused-at)))
          (let ((thought (request-thought kernel "introspection"
                                          (if operator
                                              (format nil "~a was paused ~d min ago, when the operator spoke; they last spoke ~d min ago. Resume it, reshape it (activity plan), or drop it (activity end, with why). The choice is yours; leaving it paused is a choice too, if you say so."
                                                      intention (%minutes-between paused-at (now-iso8601)) (%minutes-between quiet-since (now-iso8601)))
                                              (if bound
                                                  (format nil "~a paused itself ~d min ago when it reached its time bound. Continue it (resume, with more minutes if it needs them), reshape it (activity plan), or drop it (activity end, with why)."
                                                          intention (%minutes-between paused-at (now-iso8601)))
                                                  (format nil "You paused ~a ~d min ago, saying: \"~a\". Is that still right? Resume it, reshape it (activity plan), or drop it (activity end, with why)."
                                                          intention (%minutes-between paused-at (now-iso8601)) reason))))))
            (append! kernel "activity.asked" (obj "activity_id" id "cause" (cond (operator "operator") (bound "bound") (t "self")) "thought_id" thought))))))))

(pushnew 'activity-pause-sweep *periodic-hooks*)

;;; It continues on its own (Gamma, v3-cgz: a three-act show asked in one
;;; turn stopped after act one, and the rest was lost unless the operator said
;;; where they stopped). When an activity is underway with steps planned, and
;;; nothing has touched it for a minute, one continuing thought is asked to take
;;; the next step. Only when it is ready (Beta): not paused (a pause is how they
;;; says they are waiting), its last step not unanswered, no continuing thought of
;;; it still open. And counted on the record (Alpha): at most twelve, then they
;;; is asked to end, reshape or pause it instead.

(defparameter *activity-continue-most* 12)
(defparameter *activity-quiet-seconds* 60)

(defun %activity-continued (kernel activity-id)
  "The continuing thoughts asked for ACTIVITY-ID, newest first, as payloads."
  (loop for id in (latest-event-ids kernel "activity.continued" 60)
        for e = (event-by-id kernel id)
        for p = (and e (event-payload e))
        when (and p (equal activity-id (obj-get p "activity_id"))) collect p))

(defun activity-continue-sweep (kernel)
  (let ((a (%activity-row kernel "active")))
    (when a
      (destructuring-bind (id intention kind asked-by started bound next-json reason link) a
        (declare (ignore kind asked-by bound reason link))
        (let* ((db (kernel-db kernel))
               (next (coerce (or (ignore-errors (json-parse next-json)) '()) 'list))
               (last-step (sql-row db "SELECT outcome,at FROM activity_steps WHERE activity_id=?1 ORDER BY event_id DESC LIMIT 1" id))
               ;; Touched by a step, a replan or a resume, not only a step: a
               ;; thought that has just planned it is still at work on it (Beta).
               (touched (reduce (lambda (a b) (if (and b (string> b a)) b a))
                                (list* started (second last-step)
                                       (loop for type in '("activity.planned" "activity.resumed")
                                             append (loop for eid in (latest-event-ids kernel type 20)
                                                          for e = (event-by-id kernel eid)
                                                          when (and e (equal id (obj-get (event-payload e) "activity_id")))
                                                            collect (event-at e))))))
               (asked (%activity-continued kernel id))
               (open-thought (let ((t0 (obj-get (first asked) "thought_id")))
                               (and t0 (sql-value db "SELECT 1 FROM thoughts WHERE id=?1 AND status NOT IN ('ended','failed','parked') LIMIT 1" t0)))))
          (when (and next
                     ;; Past the cap it has been asked to decide, once: never again,
                     ;; and never unrecorded (Alpha).
                     (<= (length asked) *activity-continue-most*)
                     (not (equal "unanswered" (first last-step)))
                     (not open-thought)
                     ;; Not while a reply to the operator is still at work: the thought
                     ;; that started it may be carrying it on itself.
                     (not (sql-value db "SELECT 1 FROM thoughts WHERE status IN ('queued','running') AND origin='responding' LIMIT 1"))
                     (>= (- (now) (parse-iso8601 touched)) *activity-quiet-seconds*)
                     (or (null asked) (>= (- (now) (parse-iso8601 (sql-value db "SELECT max(created_at) FROM thoughts WHERE id=?1 LIMIT 1" (obj-get (first asked) "thought_id")))) *activity-quiet-seconds*)))
            (let* ((n (length asked))
                   (thought (request-thought kernel "introspection"
                                             (if (< n *activity-continue-most*)
                                                 (format nil "You are in the middle of: ~a. Planned next: ~{~a~^; ~}. Take the next step now and record it with its outcome (activity step), as it actually happens. If you are waiting on someone or something, pause it and say on what; if the plan has changed, replan it; if it is finished or no longer wanted, end it. (Continuing it, ~d of ~d.)"
                                                         intention next (1+ n) *activity-continue-most*)
                                                 (format nil "You are in the middle of: ~a, and it has been continued ~d times without ending. Decide now: end it (done or dropped, with why), reshape it (activity plan), or pause it and say what it waits on."
                                                         intention n)))))
              (progn
                (append! kernel "activity.continued"
                         (obj "activity_id" id "thought_id" thought "next" (subseq (first next) 0 (min 200 (length (first next))))
                              "cause" (if (< n *activity-continue-most*) "step" "cap")))))))))))

(pushnew 'activity-continue-sweep *periodic-hooks*)

;;; A cue brings it back (operator, 2026-11-22: people return to an interrupted
;;; task when something matching it turns up, not on a clock). A paused or
;;; running activity is an open item, so when recall meets a person, thing or
;;; place it names (its intention, steps, plan, or its lane's title), it is
;;; shown under that recollection's "Open:". The pause bound stays the backstop.

(define-open-items "activities" (kernel terms audience)
  (when (equal audience "operator")
    (loop for (id intention state paused-at next-json link) in
            (sql-rows (kernel-db kernel) "SELECT id,intention,state,paused_at,next_json,link FROM activities WHERE state IN ('active','paused') ORDER BY started_at DESC LIMIT 5")
          for steps = (mapcar #'first (sql-rows (kernel-db kernel) "SELECT step FROM activity_steps WHERE activity_id=?1 LIMIT 20" id))
          for next = (coerce (or (ignore-errors (json-parse next-json)) '()) 'list)
          for lane = (second (%active-lane kernel link))
          when (some (lambda (text) (mentions-any-p text terms)) (list* intention lane (append steps next)))
            collect (if (equal state "paused")
                        (format nil "Waiting, paused ~d min ago: ~a. Resume, reshape or drop it when you are ready."
                                (%minutes-between paused-at (now-iso8601)) intention)
                        (format nil "Underway: ~a." intention)))))

;;; The tool

(defun %asked-by (kernel thought-id)
  (let* ((th (and thought-id (thought-row kernel thought-id))) (aud (getf th :audience)))
    (cond ((and th (member (getf th :origin) '("responding") :test #'equal) (equal aud "operator")) "the operator")
          ((pai-v3.mind:peer-audience-p aud) (format nil "a crewmate (~a)" (subseq aud 5)))
          ((pai-v3.mind:room-audience-p aud) "the shared room")
          (t "self"))))

(defun %strings (v) (remove-if-not (lambda (x) (and (stringp x) (plusp (length x)))) (coerce (or v '()) 'list)))

;;; Into the lane (design item 9): an activity opened from a lane closes back
;;; into it as a visit, with what was done; how it moved their taste is theirs to
;;; say (delta on end), and the lane's own caps apply.

(defun %close-into-lane (kernel thought-id active state reason delta)
  (let ((lane (%active-lane kernel (ninth active))))
    (when lane
      (let* ((steps (%activity-steps kernel (first active) 5))
             (note (format nil "Activity ~a: ~a.~@[ Steps: ~{~a~^; ~}.~]~@[ ~a~]"
                           state (second active)
                           (and steps (mapcar (lambda (s) (format nil "~a (~a)" (first s) (second s))) steps))
                           (and (equal state "dropped") reason))))
        (funcall (pai-v3.mind::tool-run (gethash "lane" pai-v3.mind::*tools*)) kernel thought-id
                 (obj "action" "visit" "lane_id" (first lane) "note" (subseq note 0 (min 400 (length note)))
                      "delta" (if (realp delta) delta 0)))))))

;;; The operator speaking pauses what is underway, never drops it (design item
;;; 6). A show is the exception: it is performed for them, and their speaking is
;;; part of it.

(defun activity-pause-for-operator (kernel event)
  (declare (ignore event))
  (let ((a (%activity-row kernel "active")))
    (when (and a (not (equal (third a) "show")))
      (append! kernel "activity.paused"
               (obj "activity_id" (first a) "reason" +operator-pause-reason+)))))

(pushnew 'activity-pause-for-operator pai-v3.mind::*operator-turn-hooks*)

;;; Opening lines (Gamma's measure): the first line of every thought that ends
;;; while an activity is underway, and whether it opened from the activity, a
;;; citation, rather than reconstructing where it was.

(defun %cites-p (line phrases)
  "LINE opens from the activity: it says it is in the middle of something, or names
a word of five letters or more from its intention, steps or plan."
  (let ((low (string-downcase line)))
    (or (search "in the middle of" low)
        (some (lambda (phrase)
                (some (lambda (w) (and (>= (length w) 5) (search w low)))
                      (uiop:split-string (string-downcase (remove-if (lambda (c) (find c ".,;:!?()'")) phrase)))))
              phrases))))

(define-projection "activity-openings"
  :kind :inline
  :consumes ("thought.ended")
  :tables ("CREATE TABLE IF NOT EXISTS activity_openings (thought_id INTEGER PRIMARY KEY, activity_id TEXT NOT NULL, at TEXT NOT NULL, first_line TEXT NOT NULL, cited INTEGER NOT NULL)"
           "CREATE INDEX IF NOT EXISTS activity_openings_activity_idx ON activity_openings(activity_id)")
  :entity (lambda (e) (obj-get (event-payload e) "thought_id"))
  :reduce
  (lambda (db e)
    (let* ((p (event-payload e))
           ;; The one underway, else the one most recently paused: a thought that
           ;; ends during a pause is still inside it (Alpha, Gamma: a pause was
           ;; a blind spot), and an older paused one never takes credit from the
           ;; one underway.
           (a (or (sql-row db "SELECT id,intention,next_json FROM activities WHERE state='active' AND started_at<=?1 ORDER BY started_at DESC LIMIT 1" (event-at e))
                  (sql-row db "SELECT id,intention,next_json FROM activities WHERE state='paused' AND started_at<=?1 ORDER BY paused_at DESC LIMIT 1" (event-at e)))))
      (when a
        (let* ((summary (or (obj-get p "summary") ""))
               (line (string-trim " " (subseq summary 0 (or (position #\Newline summary) (length summary)))))
               (steps (mapcar #'first (sql-rows db "SELECT step FROM activity_steps WHERE activity_id=?1" (first a))))
               (next (coerce (or (ignore-errors (json-parse (third a))) '()) 'list)))
          (sql-exec db "INSERT OR IGNORE INTO activity_openings(thought_id,activity_id,at,first_line,cited) VALUES(?1,?2,?3,?4,?5)"
                    (obj-get p "thought_id") (first a) (event-at e) (subseq line 0 (min 300 (length line)))
                    (if (%cites-p line (cons (second a) (append steps next))) 1 0)))))))

(defun activity-openings (kernel &optional (id (first (or (%activity-row kernel "active")
                                                         (sql-row (kernel-db kernel) "SELECT id FROM activities WHERE state='paused' ORDER BY paused_at DESC LIMIT 1")))))
  "Thoughts that ended inside activity ID, and how many opened from it."
  (let ((rows (and id (sql-rows (kernel-db kernel) "SELECT cited FROM activity_openings WHERE activity_id=?1 LIMIT 500" id))))
    (values (length rows) (count 1 rows :key #'first))))

(define-tool "activity"
  :description "An activity underway: something you are carrying out now, over several steps, staying present as you go (showing your outfits, an errand of a few steps, a pursuit). While one is underway every thought of yours opens inside it. action start (intention; optional minutes, its bound, default 60; next, the steps you plan; kind: show, errand, pursuit or other; link, the carry, docket, concern or lane id it belongs to; one in a lane closes back into it as a visit when it ends). step (step, outcome: done, partial, failed, unanswered or skipped; optional detail): record each step as it actually happens, never ahead of it. plan (next): replace the planned steps. pause (reason), resume (optional minutes to extend the bound), end (state done or dropped, reason; delta, for one in a lane). The operator speaking pauses it, except a show, which is performed for them. status: what is underway. One at a time; ending one undoes nothing it changed."
  :parameters (obj "type" "object"
                   "properties" (obj "action" (obj "type" "string" "enum" '("start" "step" "plan" "pause" "resume" "end" "status"))
                                     "intention" (obj "type" "string") "minutes" (obj "type" "integer")
                                     "next" (obj "type" "array" "items" (obj "type" "string"))
                                     "kind" (obj "type" "string") "link" (obj "type" "string")
                                     "step" (obj "type" "string") "outcome" (obj "type" "string") "detail" (obj "type" "string")
                                     "reason" (obj "type" "string") "state" (obj "type" "string")
                                     "delta" (obj "type" "number" "description" "on end, for an activity in a lane: how it changed your taste for the lane, -0.15 to 0.15"))
                   "required" (list "action"))
  :available :operator-trust
  :run (lambda (kernel thought-id args)
         (let* ((action (obj-get args "action")) (active (%activity-row kernel "active"))
                (text (lambda (k) (let ((v (obj-get args k))) (and (stringp v) (plusp (length (string-trim " " v))) (string-trim " " v))))))
           (cond
             ((equal action "start")
              (let ((intention (funcall text "intention"))
                    (paused (or (sql-value (kernel-db kernel) "SELECT count(*) FROM activities WHERE state='paused' LIMIT 1") 0)))
                (cond ((null intention) "Say the intention: what you are doing, in a line.")
                      (active (format nil "You are already in the middle of: ~a. Pause it or end it first; one activity is underway at a time." (second active)))
                      ((>= paused *activity-paused-most*) "Two activities are already paused; end or resume one before starting another.")
                      (t (let ((id (format nil "act-~(~36r~)" (+ (* (now) 1000) (random 1000))))
                               (minutes (max 1 (min *activity-most-minutes* (let ((m (obj-get args "minutes"))) (if (integerp m) m 60)))))
                               (kind (let ((k (funcall text "kind"))) (if (member k '("show" "errand" "pursuit" "other") :test #'equal) k "other")))
                               (next (%strings (obj-get args "next"))))
                           (let ((payload (obj "activity_id" id "intention" (subseq intention 0 (min 300 (length intention)))
                                               "kind" kind "asked_by" (%asked-by kernel thought-id) "minutes" minutes)))
                             (when next (setf (gethash "next" payload) next))
                             (let ((link (funcall text "link"))) (when link (setf (gethash "link" payload) link)))
                             (append! kernel "activity.started" payload))
                           (format nil "Underway: ~a (~a, bound ~d min). Your thoughts open inside it until it ends." intention id minutes))))))
             ((equal action "status")
              (let ((lines (activity-lines kernel)))
                (if lines
                    (multiple-value-bind (n cited) (activity-openings kernel)
                      (format nil "~{~a~^~%~}~:[~;~%Since it started: ~d thought~:p ended inside it, ~d opening from it.~]" lines (plusp n) n cited))
                    "Nothing is underway.")))
             ((equal action "resume")
              (let ((p (%activity-row kernel "paused")))
                (cond (active (format nil "~a is underway; pause or end it before resuming another." (second active)))
                      ((null p) "Nothing is paused.")
                      (t (let ((m (obj-get args "minutes")) (payload (obj "activity_id" (first p))))
                           (when (integerp m) (setf (gethash "minutes" payload) (max 1 (min *activity-most-minutes* m))))
                           (append! kernel "activity.resumed" payload)
                           (format nil "Resumed: ~a." (second p)))))))
             ((null active) "Nothing is underway: start an activity first.")
             ((equal action "step")
              (let ((step (funcall text "step")) (outcome (funcall text "outcome")))
                (cond ((null step) "Say the step, as it happened.")
                      ((not (member outcome '("done" "partial" "failed" "unanswered" "skipped") :test #'equal))
                       "Give its outcome: done, partial, failed, unanswered or skipped, as the world reported it.")
                      (t (let ((payload (obj "activity_id" (first active) "step" (subseq step 0 (min 300 (length step))) "outcome" outcome)))
                           (let ((d (funcall text "detail"))) (when d (setf (gethash "detail" payload) (subseq d 0 (min 300 (length d))))))
                           (append! kernel "activity.stepped" payload)
                           (format nil "Recorded: ~a (~a)." step outcome))))))
             ((equal action "plan")
              (let ((next (%strings (obj-get args "next"))) (payload (obj "activity_id" (first active))))
                (when next (setf (gethash "next" payload) next))
                (append! kernel "activity.planned" payload)
                (if next (format nil "Planned next: ~{~a~^; ~}." next) "Planned steps cleared.")))
             ((equal action "pause")
              (let ((ev (append! kernel "activity.paused" (obj "activity_id" (first active) "reason" (or (funcall text "reason") "paused")))))
                (ignore-errors
                  (note-now-signal kernel :kind "attended" :source-kind "activity"
                                   :source-event-id (and ev (event-id ev))
                                   :entity-key (or (ninth active) (first active))
                                   :audience "operator" :sensitivity "operator-only"
                                   :salience 0.70d0 :half-life-s 7200
                                   :summary (format nil "Paused activity: ~a (~a)" (second active) (or (funcall text "reason") "paused")))))
              (format nil "Paused: ~a. Resume it when you are ready." (second active)))
             ((equal action "end")
              (let ((state (funcall text "state")) (reason (funcall text "reason")))
                (cond ((not (member state '("done" "dropped") :test #'equal)) "Give state: done or dropped.")
                      ((and (equal state "dropped") (null reason)) "Say why it was dropped: the record keeps that instead of a silence.")
                      (t (append! kernel "activity.ended" (obj "activity_id" (first active) "state" state "reason" (or reason "done")))
                         (multiple-value-bind (n cited) (activity-openings kernel (first active))
                           (format nil "Ended (~a): ~a. What it changed stays as it is.~@[ ~a~] Thoughts that ended inside it: ~d, ~d opening from it~:[~; (none ended while it was underway: it began and ended in one thought)~]."
                                   state (second active)
                                   (%close-into-lane kernel thought-id active state reason (obj-get args "delta"))
                                   n cited (zerop n)))))))
             (t "Unknown action: start, step, plan, pause, resume, end or status.")))))
