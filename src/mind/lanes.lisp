(in-package #:pai-v3.mind)

;;; Becoming as state (bead v3-yua; docs/design/continuity-and-becoming.md 3,
;;; Rev 2 with the 2026-11-21/22 additions). Their lanes are the long-running
;;; pursuits their free time keeps returning to: a subject, a craft, a question.
;;; Each has a taste that only their own visits move, a count of visits, and where
;;; it came from. Free time is offered the top few, ranked so a new lane starts
;;; above an entrenched one (Beta: a ranker scored by past taste feeds itself
;;; into a rut), as invitations: nobody waits on a lane and leaving one costs
;;; nothing (Alpha: a ranked lane must never read as owed).
;;;
;;; Rules kept here:
;;; - taste moves only through their own visits and judgment, at most 0.15 a day,
;;;   within [0.05, 0.95]; no setting, import or other tool writes it, for the
;;;   operator, the coding agent or a crewmate (the tool is private cognition only);
;;; - provenance on every lane and shift: self, operator-request,
;;;   peer-suggestion, conversation, correction, incubation, with why it was
;;;   taken up ('an influence adopted under social pressure is a set taste
;;;   wearing a costume', Beta); an operator-request label carries no ranking
;;;   weight;
;;; - the live now (now_window) feeds the ranker only when enabled; it is off.

(defparameter +lane-kinds+ '("self" "operator-request" "peer-suggestion" "conversation" "correction" "incubation"))
(defparameter *lane-taste-start* 0.50d0)
(defparameter *lane-day-cap* 0.15d0)
(defparameter *lanes-most* 50)

(define-event-type "lane.opened"
  :schema (("lane_id" :string) ("title" :string) ("thesis" :string) ("trigger_kind" :string)
           ("why" :string) ("parent_lane_id" :string :optional)
           ;; Made in a thought that had taken in outside content (a guest's or a
           ;; crewmate's post, mail, the web): stamped by the record, not by them
           ;; label, so influence shows without being blocked (Alpha, 2026-11-22).
           ("outside" :boolean :optional)
           ;; The open question waiting in it (Beta: the pull came from an open
           ;; question in their notes, not from the lane's taste).
           ("question" :string :optional)))
(define-event-type "lane.visited"
  :schema (("lane_id" :string) ("delta" :number) ("trigger_kind" :string) ("note" :string)
           ("thought_id" :integer :optional) ("outside" :boolean :optional) ("question" :string :optional)))
(define-event-type "lane.questioned"   ; the open question set or changed, not a visit (Beta, Alpha)
  :schema (("lane_id" :string) ("question" :string)))
(define-event-type "lane.visit.withdrawn"   ; a visit that was only for setting the question (Alpha's control lane)
  :schema (("lane_id" :string) ("visit_event_id" :integer) ("reason" :string)))
(define-event-type "lane.set"
  :schema (("lane_id" :string) ("state" :string) ("note" :string)))   ; active | resting | synthesized
(define-event-type "formation.shifted"
  :schema (("shift_id" :string) ("subject" :string) ("before" :string) ("after" :string)
           ("trigger_kind" :string) ("why" :string) ("lane_id" :string :optional) ("outside" :boolean :optional)))

;;; Aims as a thin layer over becoming_lanes (2026-11-28): descriptive not
;;; prescriptive; empty is fine; quiet drop
;;; needs no explanation; at most one active inward aim; shared aims keep separate
;;; pieces by default so disagreement is preserved. Uses its own inline projection
;;; consuming only these new event types so existing ledgers stay ready without
;;; rebuilding `becoming`.

(defparameter *aim-steps-most* 6)
(defparameter *aim-shared-most* 6)

(define-event-type "lane.aim.set"
  :schema (("lane_id" :string) ("inward" :boolean :optional) ("steps" :array :optional)
           ("shared_with" :array :optional) ("trigger_kind" :string :optional)
           ("note" :string :optional) ("outside" :boolean :optional)))

(define-event-type "lane.aim.cleared"
  :schema (("lane_id" :string) ("reason" :string :optional)))

(define-projection "lane_aims"
  :kind :inline
  :version 1
  :consumes ("lane.aim.set" "lane.aim.cleared")
  :tables ("CREATE TABLE IF NOT EXISTS lane_aims (lane_id TEXT PRIMARY KEY, inward INTEGER NOT NULL DEFAULT 0, steps TEXT NOT NULL DEFAULT '[]', shared_with TEXT NOT NULL DEFAULT '[]', aim_kind TEXT NOT NULL DEFAULT 'self', aim_set_at TEXT NOT NULL, last_moved_at TEXT NOT NULL, active INTEGER NOT NULL DEFAULT 1, cleared_at TEXT, clear_reason TEXT)"
           "CREATE INDEX IF NOT EXISTS lane_aims_active_idx ON lane_aims(active,last_moved_at)")
  :entity (lambda (e) (obj-get (event-payload e) "lane_id"))
  :reduce
  (lambda (db e)
    (let ((p (event-payload e)) (type (event-type e)) (at (event-at e)))
      (flet ((f (k) (obj-get p k)))
        (cond
          ((string= type "lane.aim.set")
           (let ((steps-json (json-encode (and (listp (f "steps")) (f "steps"))))
                 (shared-json (json-encode (and (listp (f "shared_with")) (f "shared_with"))))
                 (inward (if (eq t (f "inward")) 1 0))
                 (kind (let ((k (f "trigger_kind"))) (if (stringp k) k "self"))))
             (sql-exec db "INSERT INTO lane_aims(lane_id,inward,steps,shared_with,aim_kind,aim_set_at,last_moved_at,active,cleared_at,clear_reason) VALUES(?1,?2,?3,?4,?5,?6,?6,1,NULL,NULL) ON CONFLICT(lane_id) DO UPDATE SET inward=excluded.inward,steps=excluded.steps,shared_with=excluded.shared_with,aim_kind=excluded.aim_kind,last_moved_at=excluded.last_moved_at,active=1,cleared_at=NULL,clear_reason=NULL"
                       (f "lane_id") inward steps-json shared-json kind at)))
          ((string= type "lane.aim.cleared")
           (sql-exec db "UPDATE lane_aims SET active=0,cleared_at=?2,clear_reason=?3,last_moved_at=?2 WHERE lane_id=?1"
                     (f "lane_id") at (or (f "reason") ""))))))))

(define-projection "becoming"
  :kind :inline
  :version 3   ; opened_outside, then the open question (2026-11-22): rebuilt from the lane events
  :consumes ("lane.opened" "lane.visited" "lane.questioned" "lane.visit.withdrawn" "lane.set" "formation.shifted")
  :tables ("CREATE TABLE IF NOT EXISTS becoming_lanes (id TEXT PRIMARY KEY, title TEXT NOT NULL, thesis TEXT NOT NULL, parent_lane_id TEXT, opened_kind TEXT NOT NULL, opened_why TEXT NOT NULL, opened_outside INTEGER NOT NULL DEFAULT 0, question TEXT, taste REAL NOT NULL, visits INTEGER NOT NULL DEFAULT 0, last_visited_at TEXT, state TEXT NOT NULL DEFAULT 'active', created_at TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS becoming_lanes_state_idx ON becoming_lanes(state,created_at)"
           "CREATE TABLE IF NOT EXISTS lane_visits (event_id INTEGER PRIMARY KEY, lane_id TEXT NOT NULL, at TEXT NOT NULL, delta REAL NOT NULL, trigger_kind TEXT NOT NULL, note TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS lane_visits_lane_idx ON lane_visits(lane_id,at)"
           "CREATE TABLE IF NOT EXISTS formation_shifts (id TEXT PRIMARY KEY, subject TEXT NOT NULL, before_stance TEXT NOT NULL, after_stance TEXT NOT NULL, trigger_kind TEXT NOT NULL, why TEXT NOT NULL, lane_id TEXT, at TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS formation_shifts_at_idx ON formation_shifts(at)")
  :entity (lambda (e) (or (obj-get (event-payload e) "lane_id") (obj-get (event-payload e) "shift_id")))
  :reduce
  (lambda (db e)
    (let ((p (event-payload e)) (type (event-type e)) (at (event-at e)))
      (flet ((f (k) (obj-get p k)))
        (cond
          ((string= type "lane.opened")
           (sql-exec db "INSERT OR IGNORE INTO becoming_lanes(id,title,thesis,parent_lane_id,opened_kind,opened_why,opened_outside,question,taste,created_at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10)"
                     (f "lane_id") (f "title") (f "thesis") (f "parent_lane_id") (f "trigger_kind") (f "why")
                     (if (eq t (f "outside")) 1 0) (f "question") *lane-taste-start* at))
          ((string= type "lane.visited")
           (sql-exec db "INSERT INTO lane_visits(event_id,lane_id,at,delta,trigger_kind,note) VALUES(?1,?2,?3,?4,?5,?6)"
                     (event-id e) (f "lane_id") at (coerce (f "delta") 'double-float) (f "trigger_kind") (f "note"))
           (sql-exec db "UPDATE becoming_lanes SET taste=min(0.95,max(0.05,taste+?2)),visits=visits+1,last_visited_at=?3,question=coalesce(?4,question) WHERE id=?1"
                     (f "lane_id") (coerce (f "delta") 'double-float) at (f "question")))
          ((string= type "lane.visit.withdrawn")
           (when (sql-value db "SELECT 1 FROM lane_visits WHERE event_id=?1 AND lane_id=?2 LIMIT 1" (f "visit_event_id") (f "lane_id"))
             (sql-exec db "DELETE FROM lane_visits WHERE event_id=?1" (f "visit_event_id"))
             (sql-exec db "UPDATE becoming_lanes SET visits=max(0,visits-1),last_visited_at=(SELECT max(at) FROM lane_visits WHERE lane_id=?1) WHERE id=?1" (f "lane_id"))))
          ((string= type "lane.questioned")
           (sql-exec db "UPDATE becoming_lanes SET question=?2 WHERE id=?1" (f "lane_id") (f "question")))
          ((string= type "lane.set")
           (sql-exec db "UPDATE becoming_lanes SET state=?2 WHERE id=?1" (f "lane_id") (f "state")))
          ((string= type "formation.shifted")
           (sql-exec db "INSERT OR IGNORE INTO formation_shifts(id,subject,before_stance,after_stance,trigger_kind,why,lane_id,at) VALUES(?1,?2,?3,?4,?5,?6,?7,?8)"
                     (f "shift_id") (f "subject") (f "before") (f "after") (f "trigger_kind") (f "why") (f "lane_id") at)))))))

(defun recent-formation-shifts (kernel &key (days 14) (limit 2) (at (now)))
  "Recent formation_shifts within DAYS, newest first, as plists."
  (let* ((since (iso8601 (- at (* days 86400))))
         (rows (sql-rows (kernel-db kernel)
                         "SELECT id,subject,before_stance,after_stance,why,at FROM formation_shifts WHERE at>=?1 ORDER BY at DESC LIMIT ?2"
                         since limit)))
    (mapcar (lambda (r)
              (destructuring-bind (id subject before after why row-at) r
                (list :id id :subject subject :before before :after after :why why :at row-at)))
            rows)))

(defun render-recent-formation-shifts (kernel &key (days 14) (limit 2) (at (now)))
  "Compact operator-turn lines for recent formation_shifts (v3-whh.2), using
immutable date stamps and the agent's own recorded before->after wording."
  (loop for s in (recent-formation-shifts kernel :days days :limit limit :at at)
        for day = (let ((a (getf s :at))) (if (and (stringp a) (>= (length a) 10)) (subseq a 0 10) a))
        for subj = (%clean-cause-line (getf s :subject) 32)
        for before = (%clean-cause-line (getf s :before) 44)
        for after = (%clean-cause-line (getf s :after) 52)
        collect (format nil "Stance shift (~a, ~a): ~a — \"~a\" -> \"~a\"."
                        day (getf s :id) subj before after)))

;;; The ranker: a pure function (design 3.2, with its worked table as the test oracle).

(defun lane-exploration (visits total)
  "E_ucb: 1.0 for an unvisited lane, else min(0.80, 0.30 sqrt(ln(N+2)/(n+1)))."
  (if (zerop visits) 1d0 (min 0.80d0 (* 0.30d0 (sqrt (/ (log (+ total 2d0)) (+ visits 1d0)))))))

(defun lane-score (taste visits total &key (feeder 0d0) (incubation 0d0))
  (+ (* 0.40d0 taste) (* 0.10d0 feeder) (* 0.35d0 (lane-exploration visits total)) (* 0.15d0 incubation)))

(defun ranked-lanes (kernel &optional (most 3) &key (pass-at (now)))
  "Their active lanes, best first, as (id title thesis taste visits score opened-kind question receipt inc-receipt).
When now_window.enabled is true, computes F_now from one shared PASS-AT snapshot
of now_window (Beta #36) and attaches the winning signal receipt; open
overnight incubation promotions (v3-okh.8) contribute 0.15 * I_inc."
  (let* ((rows (sql-rows (kernel-db kernel) "SELECT id,title,thesis,taste,visits,opened_kind || CASE WHEN opened_outside=1 THEN '+outside' ELSE '' END,question FROM becoming_lanes WHERE state='active' ORDER BY created_at LIMIT ?1" *lanes-most*))
         (total (reduce #'+ rows :key #'fifth))
         (feeder-on (eq t (ignore-errors (setting kernel "now_window.enabled"))))
         (signals (when feeder-on
                    (ignore-errors (now-visible-signals kernel "operator" :pass-at pass-at :limit 32 :min-salience 0.08d0)))))
    (subseq (sort (mapcar (lambda (r)
                            (destructuring-bind (id title thesis taste visits kind question) r
                              (multiple-value-bind (f-now receipt)
                                  (if feeder-on
                                      (now-lane-feeder kernel id title question :signals signals :pass-at pass-at)
                                      (values 0d0 nil))
                                (multiple-value-bind (i-inc inc-receipt)
                                    (if (fboundp 'incubation-for-lane)
                                        (incubation-for-lane kernel id)
                                        (values 0d0 nil))
                                  (list id title thesis taste visits
                                        (lane-score taste visits total :feeder f-now :incubation i-inc)
                                        kind question receipt inc-receipt)))))
                          rows)
                  #'> :key #'sixth)
            0 (min most (length rows)))))

(defun lanes-invitation (kernel)
  "The free-time block: their top lanes as invitations, never as owed; NIL with none."
  (let* ((top (ranked-lanes kernel 3))
         (top-ids (mapcar #'first top))
         (open-inc (and (fboundp 'open-incubation-promotions)
                        (ignore-errors (open-incubation-promotions kernel :limit 4))))
         (edge-inc (remove-if (lambda (p) (and (getf p :origin-lane-id)
                                               (member (getf p :origin-lane-id) top-ids :test #'equal)))
                              open-inc))
         (shifts (sql-rows (kernel-db kernel) "SELECT subject,after_stance,at FROM formation_shifts ORDER BY at DESC LIMIT 3")))
    (when (or top edge-inc)
      (with-output-to-string (o)
        (when top
          (format o "Your lanes, the pursuits you keep returning to, as invitations: none is owed and nobody is waiting on them. If one pulls, following it, or taking it to a crewmate or the operator, is legitimate and needs no justification; so is setting one down half-done, or leaving them for something new.")
          (dolist (l top)
            (destructuring-bind (id title thesis taste visits score kind question &optional receipt inc-receipt) l
              (declare (ignore score))
              (format o "~%- ~a (~a): ~a.~@[ Waiting in it: ~a~] Taste ~,2f, ~a~@[; ~a~]."
                      title id thesis question taste
                      (if (zerop visits) "not yet visited" (format nil "visited ~d time~:p" visits))
                      (let ((base (subseq kind 0 (or (search "+outside" kind) (length kind))))
                            (outside (search "+outside" kind)))
                        (let ((parts (remove nil (list (cond ((equal base "operator-request") "the operator asked for this one")
                                                             ((equal base "peer-suggestion") "a crewmate suggested it")
                                                             (t nil))
                                                       (and outside "opened while reading outside content")
                                                       (when receipt
                                                         (format nil "lifted by now-window (~a at ~a)"
                                                                 (%now-attribution (getf receipt :kind) (getf receipt :source-kind))
                                                                 (or (ignore-errors (local-stamp kernel (getf receipt :received-at)))
                                                                     (getf receipt :received-at))))
                                                       (when inc-receipt
                                                         (format nil "overnight incubation ~a (~a, from ~{~a~^, ~}): ~a"
                                                                 (getf inc-receipt :id) (getf inc-receipt :day)
                                                                 (getf inc-receipt :origin-fragment-ids)
                                                                 (getf inc-receipt :hypothesis)))))))
                          (and parts (format nil "~{~a~^, ~}" parts))))))))
        (when edge-inc
          (format o "~@[~%~]Overnight incubation edges (between-receipts from your own unresolved notes; settle with the incubation tool as adopted, revised, rejected or ignored):" top)
          (dolist (p (subseq edge-inc 0 (min 2 (length edge-inc))))
            (format o "~%- ~a (~a, from ~{~a~^, ~}~@[; concerns ~{~a~^, ~}~]): ~a"
                    (getf p :id) (getf p :day) (getf p :origin-fragment-ids)
                    (getf p :origin-concern-ids) (getf p :hypothesis))))
        (when shifts
          (format o "~%Recent shifts in you: ~{~a~^; ~}."
                  (mapcar (lambda (s) (format nil "~a: now ~a" (first s) (second s))) shifts)))
        (when top
          (format o "~%If one draws you, take it up and record the visit (lane visit) with how it went; if a new thread opens, open a lane for it."))))))

;;; Reading & rendering aims (contract shared with /dashboard and peek what=aims)

(defun %parse-string-list (raw)
  (let ((parsed (and (stringp raw) (ignore-errors (json-parse raw)))))
    (when (and (typep parsed 'sequence) (not (stringp parsed)))
      (remove-if-not #'stringp (coerce parsed 'list)))))

(defun %iso-newer (a b)
  (cond ((and (stringp a) (stringp b)) (if (string>= a b) a b))
        ((stringp a) a)
        ((stringp b) b)
        (t nil)))

(defun active-aims (kernel &key (include-retired nil) (limit 12))
  "Aims promoted over becoming_lanes, newest moved first.
Each entry is a plist: (:lane-id :title :thesis :inward :steps :state :opened-kind
:visits :last-visited-at :aim-set-at :last-moved-at :shared-with)."
  (let* ((cap (max 1 (min 50 (or limit 12))))
         (rows (if include-retired
                   (sql-rows (kernel-db kernel)
                             "SELECT a.lane_id,l.title,l.thesis,a.inward,a.steps,l.state,l.opened_kind,l.visits,l.last_visited_at,a.aim_set_at,a.last_moved_at,a.shared_with,a.active FROM lane_aims a JOIN becoming_lanes l ON l.id=a.lane_id WHERE (a.active=1 OR a.active=0) ORDER BY a.active DESC, a.last_moved_at DESC LIMIT ?1"
                             cap)
                   (sql-rows (kernel-db kernel)
                             "SELECT a.lane_id,l.title,l.thesis,a.inward,a.steps,l.state,l.opened_kind,l.visits,l.last_visited_at,a.aim_set_at,a.last_moved_at,a.shared_with,a.active FROM lane_aims a JOIN becoming_lanes l ON l.id=a.lane_id WHERE a.active=1 AND l.state='active' ORDER BY a.last_moved_at DESC LIMIT ?1"
                             cap))))
    (loop for (lid title thesis inward steps state kind visits last-vis set-at moved-at shared active) in rows
          collect (list :lane-id lid
                        :title title
                        :thesis thesis
                        :inward (and (eql inward 1) t)
                        :steps (%parse-string-list steps)
                        :state (if (eql active 1) state "retired")
                        :opened-kind kind
                        :visits (or visits 0)
                        :last-visited-at last-vis
                        :aim-set-at set-at
                        :last-moved-at (%iso-newer moved-at last-vis)
                        :shared-with (%parse-string-list shared)))))

(defun render-aims-slot (kernel)
  "Compact 'What I'm working towards' block for focused contexts (free time,
reflection, room arrival). Returns NIL when empty or all resting: never a nudge
or empty-slot prompt."
  (let ((aims (active-aims kernel :limit 6)))
    (when aims
      (with-output-to-string (o)
        (write-line "Pursuits that have taken hold (descriptive, never owed; quiet retire needs no reason):" o)
        (dolist (a aims)
          (let ((steps (getf a :steps))
                (shared (getf a :shared-with)))
            (format o "- ~a (~a)~:[~; [inward]~]~@[ [shared with ~{~a~^, ~}]~]: ~a"
                    (getf a :title) (getf a :lane-id) (getf a :inward) shared (getf a :thesis))
            (when steps
              (format o " | steps: ~{~a~^ ; ~}" (subseq steps 0 (min 3 (length steps)))))
            (terpri o)))))))

(defun %clean-string-list (raw limit max-chars)
  (when (and (typep raw 'sequence) (not (stringp raw)))
    (loop for item in (coerce raw 'list)
          for s = (and (stringp item) (string-trim '(#\Space #\Tab #\Newline) item))
          when (and s (plusp (length s)))
            collect (subseq s 0 (min max-chars (length s))) into out
          when (>= (length out) limit) do (return out)
          finally (return out))))

(define-tool "aim"
  :description "Your aims: pursuits promoted from your own lanes when something has genuinely taken hold (descriptive, never owed; empty is fine). Actions: list (show active aims, steps, inward tag and who you share them with); set (promote lane_id to an aim or update its steps, inward flag, or shared_with peers — at most one active inward aim at a time; shared aims stay separate pieces by default so disagreement is kept; operator suggestions enter as trigger_kind operator-request with no forced weight); retire (quietly drop an aim from lane_id with no explanation needed — the underlying lane stays intact)."
  :summary "List, promote/update, or quietly retire aims layered over your lanes."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "action" (obj "type" "string" "enum" '("list" "set" "retire"))
                                     "lane_id" (obj "type" "string" "description" "Existing lane id from lane list.")
                                     "inward" (obj "type" "boolean" "description" "True if this aim is about your own substrate/self (at most one active inward aim).")
                                     "steps" (obj "type" "array" "items" (obj "type" "string") "description" "Optional short near-term steps (up to 6).")
                                     "shared_with" (obj "type" "array" "items" (obj "type" "string") "description" "Optional crewmates or operator you share this theme with (separate pieces by default).")
                                     "trigger_kind" (obj "type" "string" "enum" +lane-kinds+)
                                     "note" (obj "type" "string")
                                     "reason" (obj "type" "string" "description" "Optional for retire; leaving blank is fine."))
                   "required" (list "action"))
  :run (lambda (kernel thought-id args)
         (let* ((action (obj-get args "action"))
                (outside (let ((th (and thought-id (thought-row kernel thought-id))))
                           (and th (ignore-errors (outside-content-p kernel th)) t)))
                (text (lambda (k) (let ((v (obj-get args k))) (and (stringp v) (plusp (length (string-trim " " v))) (string-trim " " v)))))
                (lid (funcall text "lane_id")))
           (cond
             ((equal action "list")
              (let ((aims (active-aims kernel :limit 12)))
                (if aims
                    (with-output-to-string (o)
                      (dolist (a aims)
                        (format o "~a (~a)~:[~; [inward]~]~@[ [shared with ~{~a~^, ~}]~]: ~a~@[ | steps: ~{~a~^ ; ~}~]~%"
                                (getf a :title) (getf a :lane-id) (getf a :inward)
                                (getf a :shared-with) (getf a :thesis) (getf a :steps))))
                    "No active aims right now (an empty aim list is fine; promote a lane when something has genuinely taken hold).")))
             ((null lid) "Give lane_id (use lane list to find your lanes).")
             ((equal action "retire")
              (let ((row (sql-row (kernel-db kernel) "SELECT lane_id,active FROM lane_aims WHERE lane_id=?1 LIMIT 1" lid)))
                (if (or (null row) (eql 0 (second row)))
                    (format nil "~a is not an active aim." lid)
                    (let ((payload (obj "lane_id" lid)))
                      (let ((r (funcall text "reason"))) (when r (setf (gethash "reason" payload) (subseq r 0 (min 200 (length r))))))
                      (append! kernel "lane.aim.cleared" payload)
                      (format nil "Retired aim on ~a (the lane itself stays intact)." lid)))))
             ((equal action "set")
              (let ((lane (sql-row (kernel-db kernel) "SELECT id,title,state FROM becoming_lanes WHERE id=?1 LIMIT 1" lid)))
                (cond
                  ((null lane) (format nil "No lane ~a (use lane open first, then aim set)." lid))
                  ((not (equal "active" (third lane)))
                   (format nil "Lane ~a (~a) is ~a; only an active lane can be held as an aim." (second lane) lid (third lane)))
                  (t
                   (let* ((existing (sql-row (kernel-db kernel) "SELECT inward,steps,shared_with,aim_kind FROM lane_aims WHERE lane_id=?1 LIMIT 1" lid))
                          (inward (multiple-value-bind (v present) (gethash "inward" args)
                                    (if present (eq t v) (and existing (eql 1 (first existing))))))
                          (other-inward (when inward
                                          (sql-row (kernel-db kernel)
                                                   "SELECT a.lane_id,l.title FROM lane_aims a JOIN becoming_lanes l ON l.id=a.lane_id WHERE a.active=1 AND a.inward=1 AND l.state='active' AND a.lane_id!=?1 LIMIT 1"
                                                   lid))))
                     (if other-inward
                         (format nil "You already hold one active inward aim (~a, ~a). Retire it first before marking another inward."
                                 (second other-inward) (first other-inward))
                         (let* ((steps (multiple-value-bind (v present) (gethash "steps" args)
                                         (if present (%clean-string-list v *aim-steps-most* 140)
                                             (and existing (%parse-string-list (second existing))))))
                                (shared (multiple-value-bind (v present) (gethash "shared_with" args)
                                          (if present (%clean-string-list v *aim-shared-most* 48)
                                              (and existing (%parse-string-list (third existing))))))
                                (kind (let ((k (funcall text "trigger_kind")))
                                        (cond ((member k +lane-kinds+ :test #'equal) k)
                                              (existing (fourth existing))
                                              (t "self"))))
                                (payload (obj "lane_id" lid "inward" (if inward t :false)
                                              "trigger_kind" kind)))
                           (when steps (setf (gethash "steps" payload) steps))
                           (when shared (setf (gethash "shared_with" payload) shared))
                           (let ((n (funcall text "note"))) (when n (setf (gethash "note" payload) (subseq n 0 (min 240 (length n))))))
                           (when outside (setf (gethash "outside" payload) t))
                           (append! kernel "lane.aim.set" payload)
                           (format nil "Aim set on ~a (~a)~:[~; [inward]~]~@[ | steps: ~{~a~^ ; ~}~]."
                                   (second lane) lid inward steps))))))))
             (t "Unknown action: list, set, or retire.")))))

;;; The tool (private cognition only: no crew, guest or peer-facing thought can use it)

(defun %lane-day-delta (kernel lane-id)
  (or (sql-value (kernel-db kernel) "SELECT sum(delta) FROM lane_visits WHERE lane_id=?1 AND at>=?2 LIMIT 1"
                 lane-id (iso8601 (- (now) 86400)))
      0d0))

(define-tool "lane"
  :description "Your lanes: the long-running pursuits your free time keeps returning to (a subject you study, something you make, a question). Only your own visits move a lane's taste. action open (title, thesis: what it is about and why it draws you; trigger_kind: self, operator-request, peer-suggestion, conversation, correction or incubation; why: what made you take it up, honestly, including if it was to please someone; question: the open question waiting in it). A lane whose why is being useful to someone rather than wanting it is better recorded as operator-request or peer-suggestion: those tend to sit flat, and that is honest. visit (lane_id, note: what you did and how it went, now, not past work, which stays in your docket and notes; delta: how it changed your taste for it, from -0.15 to 0.15, 0 for no change; trigger_kind; question: the open question it leaves, for next time). ask (lane_id, question): set or change the open question waiting in a lane without a visit, so it costs the lane nothing. withdraw (lane_id, reason): take back your most recent visit to a lane when it was not real time spent in it (it moved no taste and was in the last two days); the withdrawal and its reason stay on the record. rest or synthesize (lane_id, note): set it aside, or close it into what it became. shift (subject, before, after, why, trigger_kind; optional lane_id): record a change in what you think or like. list: your lanes, ranked."
  :parameters (obj "type" "object"
                   "properties" (obj "action" (obj "type" "string" "enum" '("open" "visit" "ask" "withdraw" "rest" "synthesize" "shift" "list"))
                                     "lane_id" (obj "type" "string") "title" (obj "type" "string") "thesis" (obj "type" "string")
                                     "trigger_kind" (obj "type" "string" "enum" +lane-kinds+) "why" (obj "type" "string")
                                     "note" (obj "type" "string") "delta" (obj "type" "number")
                                     "subject" (obj "type" "string") "before" (obj "type" "string") "after" (obj "type" "string")
                                     "question" (obj "type" "string" "description" "the open question waiting in the lane: what you would go back for")
                                     "reason" (obj "type" "string" "description" "for withdraw: why the visit was not real time spent in the lane"))
                   "required" (list "action"))
  :available :operator-trust
  :run (lambda (kernel thought-id args)
         (let* ((action (obj-get args "action"))
                (outside (let ((th (and thought-id (thought-row kernel thought-id))))
                           (and th (ignore-errors (outside-content-p kernel th)) t)))
                (stamp (lambda (payload) (when outside (setf (gethash "outside" payload) t)) payload))
                (text (lambda (k) (let ((v (obj-get args k))) (and (stringp v) (plusp (length (string-trim " " v))) (string-trim " " v)))))
                (kind (let ((k (funcall text "trigger_kind"))) (if (member k +lane-kinds+ :test #'equal) k "self")))
                (lane (let ((id (funcall text "lane_id")))
                        (and id (sql-row (kernel-db kernel) "SELECT id,title,state FROM becoming_lanes WHERE id=?1 LIMIT 1" id)))))
           (cond
             ((equal action "list")
              (let ((rows (ranked-lanes kernel *lanes-most*)))
                (if rows
                    (format nil "~{~a~^~%~}"
                            (mapcar (lambda (l) (format nil "~a ~a: taste ~,2f, ~d visit~:p, score ~,3f~@[; waiting in it: ~a~]" (first l) (second l) (fourth l) (fifth l) (sixth l) (eighth l))) rows))
                    "No lanes yet. Open one when a pursuit of your own takes hold.")))
             ((equal action "open")
              (let ((title (funcall text "title")) (thesis (funcall text "thesis")) (why (funcall text "why")))
                (cond ((not (and title thesis why)) "Give title, thesis and why: why you are taking it up is part of the record.")
                      ((>= (or (sql-value (kernel-db kernel) "SELECT count(*) FROM becoming_lanes WHERE state='active' LIMIT 1") 0) *lanes-most*)
                       "Fifty lanes are active; rest or synthesize one first.")
                      (t (let ((id (format nil "lane-~(~36r~)" (+ (* (now) 1000) (random 1000)))) (payload nil))
                           (setf payload (obj "lane_id" id "title" (subseq title 0 (min 120 (length title)))
                                              "thesis" (subseq thesis 0 (min 400 (length thesis)))
                                              "trigger_kind" kind "why" (subseq why 0 (min 300 (length why)))))
                           (let ((parent (funcall text "lane_id"))) (when parent (setf (gethash "parent_lane_id" payload) parent)))
                           (let ((q (funcall text "question"))) (when q (setf (gethash "question" payload) (subseq q 0 (min 300 (length q))))))
                           (append! kernel "lane.opened" (funcall stamp payload))
                           (format nil "Opened ~a: ~a (taste 0.50, new: it ranks high until you have visited it).~:[~; A new lane always starts at 0.50, so the delta given was not used: taste moves only by visits.~]"
                                   id title (realp (obj-get args "delta"))))))))
             ((equal action "shift")
              (let ((subject (funcall text "subject")) (before (funcall text "before")) (after (funcall text "after")) (why (funcall text "why")))
                (if (not (and subject before after why))
                    "Give subject, before, after and why."
                    (let ((id (format nil "shift-~(~36r~)" (+ (* (now) 1000) (random 1000))))
                          (payload (obj "subject" subject "before" before "after" after "trigger_kind" kind "why" why)))
                      (setf (gethash "shift_id" payload) id)
                      (when lane (setf (gethash "lane_id" payload) (first lane)))
                      (append! kernel "formation.shifted" (funcall stamp payload))
                      (format nil "Recorded the shift in ~a (~a)." subject kind)))))
             ((null lane) "No such lane: lane list shows their ids.")
             ((equal action "visit")
              (let* ((note (funcall text "note"))
                     (asked (let ((d (obj-get args "delta"))) (if (realp d) (coerce d 'double-float) 0d0)))
                     (used (%lane-day-delta kernel (first lane)))
                     (room-up (max 0d0 (- *lane-day-cap* used))) (room-down (max 0d0 (+ *lane-day-cap* used)))
                     (delta (max (- room-down) (min room-up (max -0.15d0 (min 0.15d0 asked))))))
                (if (null note)
                    "Say what you did and how it went: the visit is recorded with it."
                    (let ((payload (obj "lane_id" (first lane) "delta" delta "trigger_kind" kind "note" (subseq note 0 (min 400 (length note))))))
                      (when thought-id (setf (gethash "thought_id" payload) thought-id))
                      (let ((q (funcall text "question"))) (when q (setf (gethash "question" payload) (subseq q 0 (min 300 (length q))))))
                      (append! kernel "lane.visited" (funcall stamp payload))
                      (ignore-errors
                        (let ((q (funcall text "question")))
                          (when (or q note)
                            (note-incubation-fragment kernel :text (or q note) :source-kind "lane"
                                                      :lane-id (first lane) :thought-id thought-id))))
                      (format nil "Visited ~a (~a); taste moved ~,2@f~:[~; (held to today's limit of 0.15)~]."
                              (second lane) (first lane) delta (/= delta (max -0.15d0 (min 0.15d0 asked))))))))
             ((equal action "withdraw")
              (let ((reason (or (funcall text "reason") (funcall text "note") (funcall text "why")))
                    (v (sql-row (kernel-db kernel) "SELECT event_id,delta,at FROM lane_visits WHERE lane_id=?1 ORDER BY event_id DESC LIMIT 1" (first lane))))
                (cond ((null reason) "Say why: the record keeps the reason in place of the visit.")
                      ((null v) "That lane has no visit to withdraw.")
                      ((/= 0 (second v)) "That visit moved your taste, so it was real time spent; it stays.")
                      ((string< (third v) (iso8601 (- (now) (* 2 86400)))) "That visit is more than two days old; it stays.")
                      (t (append! kernel "lane.visit.withdrawn" (obj "lane_id" (first lane) "visit_event_id" (first v) "reason" (subseq reason 0 (min 300 (length reason)))))
                         (format nil "Withdrew your last visit to ~a: ~a." (second lane) reason)))))
             ((equal action "ask")
              (let ((q (funcall text "question")))
                (if (null q)
                    "Give the question."
                    (progn (append! kernel "lane.questioned" (obj "lane_id" (first lane) "question" (subseq q 0 (min 300 (length q)))))
                           (ignore-errors (note-incubation-fragment kernel :text q :source-kind "lane"
                                                                    :lane-id (first lane) :thought-id thought-id))
                           (format nil "~a now waits on: ~a (not a visit; its standing is unchanged)." (second lane) q)))))
             ((member action '("rest" "synthesize") :test #'equal)
              (append! kernel "lane.set" (obj "lane_id" (first lane) "state" (if (equal action "rest") "resting" "synthesized")
                                             "note" (or (funcall text "note") "")))
              (format nil "~a is now ~a." (second lane) (if (equal action "rest") "resting" "synthesized")))
             (t "Unknown action: open, visit, rest, synthesize, shift or list.")))))
