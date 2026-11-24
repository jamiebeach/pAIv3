(in-package #:pai-v3.mind)

;;; Overnight incubation & Between-Receipt (bead v3-okh.8;
;;; docs/design/continuity-and-becoming.md §2, Rev 2):
;;;
;;; Between discrete thoughts, unresolved fragments from concerns, lanes, and
;;; now_window accumulate in a bounded fragment pile (<= 64 active rows, 14-day
;;; TTL). Once a night, a consolidation task finds cross-concern / cross-lane
;;; semantic bridges (<= 12 fragments, <= 25% of remaining consolidation budget)
;;; and emits <= 2 incubation.promoted Between-Receipts.
;;;
;;; Guardrails from the crew review (Beta #12/#28, Gamma #25, Alpha #29):
;;; - Content provenance ('between-receipt'): every promoted hypothesis carries
;;;   its origin_fragment_ids, origin_concern_ids, origin_lane_id, trigger_kind,
;;;   and day, so 'something shifted between thoughts' is verifiable.
;;; - Arrival-changed = behavior-changed: open promotions feed I_inc (0.15 weight)
;;;   into v3-yua's free-time ranker and surface as unvisited edges when unattached.
;;; - Recognizable fallibility: incubation.outcome records adopted, revised,
;;;   rejected, or ignored — rejected hypotheses stay visibly recorded as theirs.
;;; - Neutrality: overnight incubation never interrupts a running thought.

(defparameter +incubation-sources+ '("concern" "lane" "free_time" "now_window"))
(defparameter +incubation-triggers+ '("incubation" "correction" "conversation"))
(defparameter +incubation-outcomes+ '("adopted" "revised" "rejected" "ignored"))
(defparameter *incubation-max-fragments* 64)
(defparameter *incubation-ttl-seconds* (* 14 86400))
(defparameter *incubation-max-per-night* 2)
(defparameter *incubation-scan-fragments* 12)
(defparameter *incubation-neighbors-per-fragment* 5)

(defvar *incubation-synthesizer* nil
  "Optional test/override hook: (lambda (kernel pair)) -> (values hypothesis score)
or NIL. When NIL, uses one bounded model call if a profile and budget exist,
else a deterministic bridge summary from the two fragments.")

(define-event-type "incubation.fragment"
  :schema (("id" :string)
           ("text" :string)
           ("source_kind" :string)
           ("concern_id" :string :optional)
           ("lane_id" :string :optional)
           ("thought_id" :integer :optional)))

(define-event-type "incubation.promoted"
  :schema (("id" :string)
           ("day" :string)
           ("from_thought_id" :integer :optional)
           ("origin_fragment_ids" :array)
           ("origin_concern_ids" :array :optional)
           ("origin_lane_id" :string :optional)
           ("trigger_kind" :string)
           ("hypothesis" :string)
           ("score" :number)))

(define-event-type "incubation.outcome"
  :schema (("promotion_id" :string)
           ("outcome" :string)
           ("note" :string :optional)
           ("thought_id" :integer :optional)))

(defun %prune-incubation-fragments (db at)
  "Deterministically expire fragments older than 14 days and cap at 64 rows,
using AT (the event's timestamp, never the wall clock)."
  (let* ((cutoff (iso8601 (- (parse-iso8601 at) *incubation-ttl-seconds*)))
         (rows (sql-rows db "SELECT id,at FROM incubation_fragments WHERE state=?1 ORDER BY at ASC LIMIT 120" "active"))
         (live '()))
    (dolist (r rows)
      (if (string< (second r) cutoff)
          (sql-exec db "DELETE FROM incubation_fragments WHERE id=?1" (first r))
          (push (first r) live)))
    (setf live (nreverse live))
    (when (> (length live) *incubation-max-fragments*)
      (loop repeat (- (length live) *incubation-max-fragments*)
            for id in live
            do (sql-exec db "DELETE FROM incubation_fragments WHERE id=?1" id)))))

(define-projection "incubation"
  :kind :inline
  :consumes ("incubation.fragment" "incubation.promoted" "incubation.outcome")
  :tables ("CREATE TABLE IF NOT EXISTS incubation_fragments (id TEXT PRIMARY KEY, state TEXT NOT NULL DEFAULT 'active', text TEXT NOT NULL, source_kind TEXT NOT NULL, concern_id TEXT, lane_id TEXT, thought_id INTEGER, at TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS incubation_fragments_state_idx ON incubation_fragments(state,at)"
           "CREATE TABLE IF NOT EXISTS incubation_promotions (id TEXT PRIMARY KEY, state TEXT NOT NULL DEFAULT 'open', day TEXT NOT NULL, from_thought_id INTEGER, origin_fragment_ids TEXT NOT NULL, origin_concern_ids TEXT NOT NULL, origin_lane_id TEXT, trigger_kind TEXT NOT NULL, hypothesis TEXT NOT NULL, score REAL NOT NULL, outcome_note TEXT, outcome_thought_id INTEGER, at TEXT NOT NULL, settled_at TEXT)"
           "CREATE INDEX IF NOT EXISTS incubation_promotions_state_idx ON incubation_promotions(state,at)"
           "CREATE INDEX IF NOT EXISTS incubation_promotions_lane_idx ON incubation_promotions(origin_lane_id,state,at)")
  :entity (lambda (e) (or (obj-get (event-payload e) "id") (obj-get (event-payload e) "promotion_id")))
  :reduce
  (lambda (db e)
    (let ((p (event-payload e)) (type (event-type e)) (at (event-at e)))
      (flet ((f (k) (obj-get p k)))
        (cond
          ((string= type "incubation.fragment")
           (sql-exec db "INSERT OR REPLACE INTO incubation_fragments(id,state,text,source_kind,concern_id,lane_id,thought_id,at) VALUES(?1,'active',?2,?3,?4,?5,?6,?7)"
                     (f "id") (f "text") (f "source_kind") (f "concern_id") (f "lane_id") (f "thought_id") at)
           (%prune-incubation-fragments db at))
          ((string= type "incubation.promoted")
           (sql-exec db "INSERT OR IGNORE INTO incubation_promotions(id,state,day,from_thought_id,origin_fragment_ids,origin_concern_ids,origin_lane_id,trigger_kind,hypothesis,score,at) VALUES(?1,'open',?2,?3,?4,?5,?6,?7,?8,?9,?10)"
                     (f "id") (f "day") (f "from_thought_id")
                     (json-encode (or (f "origin_fragment_ids") '()))
                     (json-encode (or (f "origin_concern_ids") '()))
                     (f "origin_lane_id") (f "trigger_kind") (f "hypothesis")
                     (coerce (f "score") 'double-float) at))
          ((string= type "incubation.outcome")
           (sql-exec db "UPDATE incubation_promotions SET state=?2,outcome_note=?3,outcome_thought_id=?4,settled_at=?5 WHERE id=?1"
                     (f "promotion_id") (f "outcome") (f "note") (f "thought_id") at)))))))

(defun %clip-incubation (text &optional (most 320))
  (let ((clean (substitute #\Space #\Newline (string-trim '(#\Space #\Newline #\Tab) (or text "")))))
    (if (> (length clean) most) (subseq clean 0 most) clean)))

(defun note-incubation-fragment (kernel &key text (source-kind "concern") concern-id lane-id thought-id)
  "Record an unresolved fragment for overnight incubation (v3-okh.8). Returns id or NIL."
  (let ((clean (%clip-incubation text 320)))
    (when (plusp (length clean))
      (let* ((sk (if (member source-kind +incubation-sources+ :test #'equal) source-kind "concern"))
             (id (format nil "frag-~(~36r~)-~(~36r~)" (+ (* (now) 1000) (random 1000)) (random 46656)))
             (payload (obj "id" id "text" clean "source_kind" sk)))
        (when (and (stringp concern-id) (plusp (length concern-id))) (setf (gethash "concern_id" payload) concern-id))
        (when (and (stringp lane-id) (plusp (length lane-id))) (setf (gethash "lane_id" payload) lane-id))
        (when (integerp thought-id) (setf (gethash "thought_id" payload) thought-id))
        (append! kernel "incubation.fragment" payload)
        id))))

;;; Reading promotions & feeding v3-yua

(defun %promotion-plist (row)
  (destructuring-bind (id state day from-tid frags concerns lane trigger hyp score note out-tid at settled-at) row
    (list :id id :state state :day day :from-thought-id from-tid
          :origin-fragment-ids (coerce (or (ignore-errors (json-parse frags)) '()) 'list)
          :origin-concern-ids (coerce (or (ignore-errors (json-parse concerns)) '()) 'list)
          :origin-lane-id lane :trigger-kind trigger :hypothesis hyp
          :score (coerce score 'double-float) :outcome-note note
          :outcome-thought-id out-tid :at at :settled-at settled-at)))

(defun open-incubation-promotions (kernel &key (limit 6))
  "Open Between-Receipts awaiting the agent's judgment, highest score first."
  (let ((rows (sql-rows (kernel-db kernel)
                        "SELECT id,state,day,from_thought_id,origin_fragment_ids,origin_concern_ids,origin_lane_id,trigger_kind,hypothesis,score,outcome_note,outcome_thought_id,at,settled_at FROM incubation_promotions WHERE state=?1 ORDER BY at DESC LIMIT ?2"
                        "open" (max 1 (min 20 limit)))))
    (sort (mapcar #'%promotion-plist rows) #'> :key (lambda (p) (getf p :score)))))

(defun incubation-for-lane (kernel lane-id)
  "(values score promotion-plist-or-nil) for the strongest open Between-Receipt
belonging to LANE-ID."
  (let ((rows (and (stringp lane-id)
                   (sql-rows (kernel-db kernel)
                             "SELECT id,state,day,from_thought_id,origin_fragment_ids,origin_concern_ids,origin_lane_id,trigger_kind,hypothesis,score,outcome_note,outcome_thought_id,at,settled_at FROM incubation_promotions WHERE origin_lane_id=?1 AND state=?2 ORDER BY at DESC LIMIT 5"
                             lane-id "open"))))
    (if (null rows)
        (values 0d0 nil)
        (let ((best (first (sort (mapcar #'%promotion-plist rows) #'> :key (lambda (p) (getf p :score))))))
          (values (max 0d0 (min 1d0 (getf best :score))) best)))))

(defun settle-incubation (kernel promotion-id outcome &key note thought-id)
  "Record the agent's judgment on PROMOTION-ID: adopted, revised, rejected, or ignored."
  (cond ((not (member outcome +incubation-outcomes+ :test #'equal))
         (values nil "outcome must be adopted, revised, rejected or ignored"))
        ((null (sql-row (kernel-db kernel) "SELECT id FROM incubation_promotions WHERE id=?1 LIMIT 1" promotion-id))
         (values nil "no such incubation promotion"))
        (t (let ((payload (obj "promotion_id" promotion-id "outcome" outcome)))
             (when (and (stringp note) (plusp (length (string-trim " " note))))
               (setf (gethash "note" payload) (%clip-incubation note 300)))
             (when (integerp thought-id) (setf (gethash "thought_id" payload) thought-id))
             (append! kernel "incubation.outcome" payload)
             (values promotion-id nil)))))

;;; Semantic cross-thread bridging & nightly consolidation task

(defun %inc-words (text)
  (remove-duplicates
   (remove-if (lambda (w) (< (length w) 5))
              (uiop:split-string (string-downcase (remove-if (lambda (c) (find c ".,;:!?()'\"[]{}")) (or text "")))))
   :test #'equal))

(defun %inc-cosine (va vb)
  (let ((dot 0d0) (na 0d0) (nb 0d0))
    (loop for x in va for y in vb do (incf dot (* x y)) (incf na (* x x)) (incf nb (* y y)))
    (if (or (zerop na) (zerop nb)) 0d0 (/ dot (sqrt (* na nb))))))

(defun %inc-similarity (a b va vb)
  (cond ((and va vb) (max 0d0 (%inc-cosine va vb)))
        (t (let* ((wa (%inc-words (second a)))
                  (wb (%inc-words (second b)))
                  (shared (length (intersection wa wb :test #'equal)))
                  (denom (max 1 (min (length wa) (length wb)))))
             (coerce (/ shared denom) 'double-float)))))

(defun %different-threads-p (a b)
  "True when fragments A and B belong to distinct concerns or lanes (cross-thread bridge)."
  (let ((ca (fourth a)) (la (fifth a))
        (cb (fourth b)) (lb (fifth b)))
    (or (and ca cb (not (equal ca cb)))
        (and la lb (not (equal la lb)))
        (and (or ca la) (or cb lb) (not (and (equal ca cb) (equal la lb)))))))

(defun %existing-fragment-pairs (kernel)
  (let ((pairs '()))
    (dolist (r (sql-rows (kernel-db kernel)
                         "SELECT origin_fragment_ids FROM incubation_promotions WHERE state=?1 ORDER BY at DESC LIMIT 40" "open")
               pairs)
      (let ((ids (coerce (or (ignore-errors (json-parse (first r))) '()) 'list)))
        (push (sort (copy-list ids) #'string<) pairs)))))

(defun %synthesize-incubation (kernel frag-a frag-b sim budget-cap)
  "Turn a high-scoring cross-thread pair into (values hypothesis score).
Uses *incubation-synthesizer* when set, else one bounded consolidation model
call when budget permits, else a deterministic grounded bridge line."
  (if *incubation-synthesizer*
      (funcall *incubation-synthesizer* kernel (list frag-a frag-b sim))
      (let ((profile (and (>= budget-cap 5000) (ignore-errors (profile-for kernel "consolidation")))))
        (or (when profile
              (handler-case
                  (let* ((prompt (format nil "Two unresolved notes from your own earlier thoughts surfaced close together overnight (similarity ~,2f):~%1. [~a~@[, concern ~a~]~@[, lane ~a~]]: ~a~%2. [~a~@[, concern ~a~]~@[, lane ~a~]]: ~a~%~%In one concise sentence (<=260 chars), state a single falsifiable hypothesis connecting these two threads that could be checked or proven wrong next time. If they have no genuine connection, reply NONE."
                                         sim (first frag-a) (fourth frag-a) (fifth frag-a) (second frag-a)
                                         (first frag-b) (fourth frag-b) (fifth frag-b) (second frag-b)))
                         (res (complete kernel profile
                                        (list (obj "role" "system" "content" "You synthesize overnight cross-thread hypotheses for your own future self. Ground strictly in the two fragments given; stay falsifiable.")
                                              (obj "role" "user" "content" prompt))
                                        :lane "consolidation"))
                         (txt (%clip-incubation (or (obj-get res "text") "") 300)))
                    (when (and (plusp (length txt)) (not (equalp txt "NONE")))
                      (values txt (max 0.35d0 (min 0.95d0 sim)))))
                (error () nil)))
            (values (%clip-incubation
                     (format nil "Possible link (~,2f) between ~a and ~a: compare \"~a\" with \"~a\"."
                             sim (or (fifth frag-a) (fourth frag-a) (first frag-a))
                             (or (fifth frag-b) (fourth frag-b) (first frag-b))
                             (%clip-incubation (second frag-a) 90)
                             (%clip-incubation (second frag-b) 90))
                     320)
                    (max 0.35d0 (min 0.90d0 sim)))))))

(defun run-incubation-pass (kernel &optional (day (subseq (now-iso8601) 0 10)))
  "Run one bounded overnight incubation pass: <= 12 active fragments (plus
relevant now_window signals), <= 5 neighbors per fragment, <= 25% of remaining
consolidation budget, emitting <= 2 incubation.promoted Between-Receipts."
  (let* ((budget-cap (floor (consolidation-budget-left kernel) 4))
         (rows (sql-rows (kernel-db kernel)
                         "SELECT id,text,source_kind,concern_id,lane_id,thought_id,at FROM incubation_fragments WHERE state=?1 ORDER BY at DESC LIMIT ?2"
                         "active" *incubation-scan-fragments*))
         ;; Pull high-salience now_window residue linked to an open lane/concern as extra candidates (up to 12 total)
         (extra (when (< (length rows) *incubation-scan-fragments*)
                  (loop for sig in (ignore-errors (now-visible-signals kernel "operator" :limit 6 :min-salience 0.25d0))
                        for ek = (getf sig :entity-key)
                        when (and ek (plusp (length ek))
                                  (or (uiop:string-prefix-p "lane-" ek) (uiop:string-prefix-p "c-" ek)))
                          collect (list (getf sig :id) (getf sig :summary) "now_window"
                                        (and (uiop:string-prefix-p "c-" ek) ek)
                                        (and (uiop:string-prefix-p "lane-" ek) ek)
                                        nil (getf sig :received-at)))))
         (pool (subseq (append rows extra) 0 (min *incubation-scan-fragments* (+ (length rows) (length extra)))))
         (vecs (mapcar (lambda (f) (ignore-errors (decode-vector (embed (second f) kernel)))) pool))
         (existing (%existing-fragment-pairs kernel))
         (candidates '()))
    (loop for i from 0 below (length pool)
          for fa = (nth i pool)
          for va = (nth i vecs)
          for neighbors = (loop for j from (1+ i) below (length pool)
                                for fb = (nth j pool)
                                for vb = (nth j vecs)
                                when (%different-threads-p fa fb)
                                  collect (list (%inc-similarity fa fb va vb) fa fb))
          for top-n = (subseq (sort neighbors #'> :key #'first)
                              0 (min *incubation-neighbors-per-fragment* (length neighbors)))
          do (dolist (cand top-n)
               (when (>= (first cand) 0.25d0)
                 (push cand candidates))))
    (setf candidates (sort candidates #'> :key #'first))
    (let ((promoted '()))
      (dolist (cand candidates)
        (when (>= (length promoted) *incubation-max-per-night*) (return))
        (destructuring-bind (sim fa fb) cand
          (let ((key (sort (list (first fa) (first fb)) #'string<)))
            (unless (member key existing :test #'equal)
              (multiple-value-bind (hyp score) (%synthesize-incubation kernel fa fb sim budget-cap)
                (when (and (stringp hyp) (plusp (length hyp)))
                  (let* ((pid (format nil "inc-~(~36r~)-~(~36r~)" (+ (* (now) 1000) (random 1000)) (random 46656)))
                         (concerns (remove-duplicates (remove nil (list (fourth fa) (fourth fb))) :test #'equal))
                         (lane (or (fifth fa) (fifth fb)))
                         (tid (or (sixth fa) (sixth fb)))
                         (payload (obj "id" pid "day" day
                                       "origin_fragment_ids" (list (first fa) (first fb))
                                       "trigger_kind" "incubation"
                                       "hypothesis" (%clip-incubation hyp 320)
                                       "score" (max 0.05d0 (min 1.0d0 (coerce (or score sim) 'double-float))))))
                    (when concerns (setf (gethash "origin_concern_ids" payload) concerns))
                    (when lane (setf (gethash "origin_lane_id" payload) lane))
                    (when (integerp tid) (setf (gethash "from_thought_id" payload) tid))
                    (append! kernel "incubation.promoted" payload)
                    (push key existing)
                    (push pid promoted))))))))
      (obj "fragments" (length pool) "candidates" (length candidates) "promoted" (length promoted) "ids" (nreverse promoted)))))

(define-consolidation "incubation" (kernel work)
  (run-incubation-pass kernel (or (obj-get (getf work :payload) "day") (subseq (now-iso8601) 0 10))))

;;; Tool for inspecting & settling Between-Receipts (private cognition only)

(define-tool "incubation"
  :description "Overnight incubation & Between-Receipts (v3-okh.8): inspect hypotheses that formed overnight across your open concerns and lanes, and settle them honestly as adopted, revised, rejected, or ignored (rejected ones stay on record as yours). action: list (show open and recent settled receipts), settle (promotion_id, outcome: adopted|revised|rejected|ignored, optional note), note (text, optional concern_id or lane_id: drop an unresolved fragment into the overnight pile)."
  :parameters (obj "type" "object"
                   "properties" (obj "action" (obj "type" "string" "enum" '("list" "settle" "note"))
                                     "promotion_id" (obj "type" "string")
                                     "outcome" (obj "type" "string" "enum" +incubation-outcomes+)
                                     "note" (obj "type" "string")
                                     "text" (obj "type" "string")
                                     "concern_id" (obj "type" "string")
                                     "lane_id" (obj "type" "string"))
                   "required" (list "action"))
  :available :operator-trust
  :run (lambda (kernel thought-id args)
         (let ((action (obj-get args "action")))
           (cond
             ((equal action "note")
              (let ((id (note-incubation-fragment kernel
                                                  :text (obj-get args "text")
                                                  :source-kind (if (obj-get args "lane_id") "lane" "concern")
                                                  :concern-id (obj-get args "concern_id")
                                                  :lane-id (obj-get args "lane_id")
                                                  :thought-id thought-id)))
                (if id (format nil "Kept fragment ~a for overnight incubation." id)
                    "Give text for the fragment.")))
             ((equal action "settle")
              (multiple-value-bind (ok err)
                  (settle-incubation kernel (or (obj-get args "promotion_id") "") (or (obj-get args "outcome") "")
                                     :note (obj-get args "note") :thought-id thought-id)
                (if ok
                    (format nil "Settled ~a as ~a." ok (obj-get args "outcome"))
                    (format nil "Not settled: ~a." err))))
             ((equal action "list")
              (let ((open (open-incubation-promotions kernel :limit 8))
                    (settled (mapcar #'%promotion-plist
                                     (sql-rows (kernel-db kernel)
                                               "SELECT id,state,day,from_thought_id,origin_fragment_ids,origin_concern_ids,origin_lane_id,trigger_kind,hypothesis,score,outcome_note,outcome_thought_id,at,settled_at FROM incubation_promotions WHERE state IN ('adopted','revised','rejected','ignored') ORDER BY at DESC LIMIT 6"))))
                (if (and (null open) (null settled))
                    "No overnight incubation receipts yet."
                    (with-output-to-string (o)
                      (when open
                        (format o "Open overnight receipts:")
                        (dolist (p open)
                          (format o "~%- ~a (~a, score ~,2f, from ~{~a~^, ~}~@[; lane ~a~]): ~a"
                                  (getf p :id) (getf p :day) (getf p :score)
                                  (getf p :origin-fragment-ids) (getf p :origin-lane-id) (getf p :hypothesis))))
                      (when settled
                        (format o "~@[~%~]Recent settled receipts:" open)
                        (dolist (p settled)
                          (format o "~%- ~a [~a]: ~a~@[ (~a)~]"
                                  (getf p :id) (getf p :state) (getf p :hypothesis) (getf p :outcome-note))))))))
             (t "Unknown action: list, settle or note.")))))
