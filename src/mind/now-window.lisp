(in-package #:pai-v3.mind)

;;; Now-window (bead v3-j2u.4; docs/design/continuity-and-becoming.md §1.1):
;;; an unchosen, decaying working memory that every thought and sense feeds.
;;;
;;; Guardrails from the crew review (Beta #33/#36, Alpha #34/#37, Gamma):
;;; - Neutrality firewall (v3-j2u.7): the Now-window NEVER interrupts and NEVER
;;;   decides task-head arrival. It accumulates and decays; it is read when a
;;;   thought opens or when v3-yua ranks free-time lanes.
;;; - One switch: now_window.enabled (default :false). Both :stream replacement
;;;   and v3-yua's feeder read this single setting.
;;; - Authoritative write path: NOTE-NOW-SIGNAL is the single writer of
;;;   "now.signal" events.
;;; - One canonical decay function: NOW-DECAYED-SALIENCE computed at one shared
;;;   PASS-AT timestamp across both :stream rendering and v3-yua's feeder.
;;; - Unified audience filter & attribution: NOW-VISIBLE-SIGNALS enforces
;;;   sensitivities-for and audience boundaries in one code path and returns
;;;   full receipts (source_kind, source_event_id, received_at).

(defparameter +now-kinds+ '("watch" "affect" "failure" "arrival" "attended"))
(defparameter +now-source-kinds+ '("drift" "feel" "appraisal" "watch" "body" "tool" "activity"))
(defparameter *now-window-max-rows* 128 "Hard row ceiling on now_window.")
(defparameter *now-window-prune-below* 0.05d0 "Prune rows decayed below this on insert.")

(define-setting "now_window.enabled"
  :type :boolean :default :false :group "Attention"
  :description "Replace newest-8 in 'What I noticed between thoughts' with the decaying, receipted Now-window and feed its live salience into v3-yua's free-time ranker (v3-j2u.4).")

(define-event-type "now.signal"
  :schema (("id" :string)
           ("kind" :string)
           ("source_event_id" :integer :optional)
           ("source_kind" :string)
           ("audience" :string)
           ("sensitivity" :string)
           ("entity_key" :string :optional)
           ("summary" :string)
           ("salience" :number)
           ("half_life_s" :integer)))

(defun now-decayed-salience (salience half-life-s as-of pass-at)
  "Canonical exponential decay: SALIENCE * 2^(-(PASS-AT - AS-OF) / HALF-LIFE-S),
computed at one shared PASS-AT (universal time integer or ISO-8601 string)."
  (let* ((t-now (if (integerp pass-at) pass-at (parse-iso8601 pass-at)))
         (t-was (if (integerp as-of) as-of (parse-iso8601 as-of)))
         (dt (max 0 (- t-now t-was)))
         (hl (max 1d0 (coerce half-life-s 'double-float))))
    (* (coerce salience 'double-float) (expt 2d0 (- (/ dt hl))))))

(defun %prune-now-window (db at)
  "Deterministically prune decayed (< 0.05) rows and cap now_window at 128 rows,
using AT (the event's timestamp, never the wall clock)."
  (let ((rows (sql-rows db "SELECT id,salience,half_life_s,as_of FROM now_window WHERE state=?1 ORDER BY as_of ASC LIMIT 200" "active"))
        (live '()))
    (dolist (r rows)
      (destructuring-bind (id sal hl as-of) r
        (let ((d (now-decayed-salience sal hl as-of at)))
          (if (< d *now-window-prune-below*)
              (sql-exec db "DELETE FROM now_window WHERE id=?1" id)
              (push (cons d id) live)))))
    (when (> (length live) *now-window-max-rows*)
      (let ((sorted (sort live #'< :key #'car)))
        (loop repeat (- (length sorted) *now-window-max-rows*)
              for pair in sorted
              do (sql-exec db "DELETE FROM now_window WHERE id=?1" (cdr pair)))))))

(define-projection "now_window"
  :kind :inline
  :consumes ("now.signal")
  :tables ("CREATE TABLE IF NOT EXISTS now_window (id TEXT PRIMARY KEY, state TEXT NOT NULL DEFAULT 'active', kind TEXT NOT NULL, source_event_id INTEGER, source_kind TEXT NOT NULL, audience TEXT NOT NULL, sensitivity TEXT NOT NULL, entity_key TEXT, summary TEXT NOT NULL, salience REAL NOT NULL, half_life_s INTEGER NOT NULL, as_of TEXT NOT NULL, received_at TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS now_window_state_idx ON now_window(state,as_of)"
           "CREATE INDEX IF NOT EXISTS now_window_entity_idx ON now_window(entity_key,as_of)")
  :entity (lambda (e) (obj-get (event-payload e) "id"))
  :reduce
  (lambda (db e)
    (let ((p (event-payload e)) (at (event-at e)))
      (flet ((f (k) (obj-get p k)))
        (sql-exec db "INSERT OR REPLACE INTO now_window(id,state,kind,source_event_id,source_kind,audience,sensitivity,entity_key,summary,salience,half_life_s,as_of,received_at) VALUES(?1,'active',?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12)"
                  (f "id") (f "kind") (f "source_event_id") (f "source_kind")
                  (f "audience") (f "sensitivity") (f "entity_key") (f "summary")
                  (coerce (f "salience") 'double-float) (f "half_life_s") at at)
        (%prune-now-window db at)))))

(defun %clip-now-summary (text)
  (let ((clean (substitute #\Space #\Newline (string-trim '(#\Space #\Newline #\Tab) (or text "")))))
    (if (> (length clean) 240) (subseq clean 0 240) clean)))

(defun note-now-signal (kernel &key kind source-kind summary (salience 0.5d0) (half-life-s 7200)
                                 (audience "operator") (sensitivity "operator-only")
                                 source-event-id entity-key)
  "Authoritative write path for the Now-window (v3-j2u.4). Appends a small,
receipted now.signal event. Returns the new signal id, or NIL if SUMMARY is empty."
  (let ((text (%clip-now-summary summary)))
    (when (plusp (length text))
      (let* ((k (if (member kind +now-kinds+ :test #'equal) kind "attended"))
             (sk (if (member source-kind +now-source-kinds+ :test #'equal) source-kind "tool"))
             (aud (if (and (stringp audience) (plusp (length audience))) audience "operator"))
             (sens (if (and (stringp sensitivity) (valid-sensitivity-p sensitivity)) sensitivity "operator-only"))
             (sal (max 0.01d0 (min 1.0d0 (coerce (if (realp salience) salience 0.5d0) 'double-float))))
             (hl (max 300 (min 86400 (if (integerp half-life-s) half-life-s 7200))))
             (id (format nil "now-~(~36r~)-~(~36r~)" (+ (* (now) 1000) (random 1000)) (random 46656)))
             (payload (obj "id" id "kind" k "source_kind" sk "audience" aud "sensitivity" sens
                           "summary" text "salience" sal "half_life_s" hl)))
        (when (integerp source-event-id) (setf (gethash "source_event_id" payload) source-event-id))
        (when (and (stringp entity-key) (plusp (length entity-key)))
          (setf (gethash "entity_key" payload) (subseq entity-key 0 (min 120 (length entity-key)))))
        (append! kernel "now.signal" payload)
        id))))

(defun %now-audience-visible-p (allowed-sensitivities request-audience row-audience row-sensitivity)
  (and (member row-sensitivity allowed-sensitivities :test #'equal)
       (or (equal request-audience "operator")
           (equal request-audience row-audience)
           (member row-audience '("public" "external") :test #'equal))))

(defun now-visible-signals (kernel audience &key (pass-at (now)) (limit 16) (min-salience 0.08d0))
  "Unified audience filter, decay, and receipt path for the Now-window.
Returns up to LIMIT plists sorted by decayed salience descending, each carrying:
(:id :summary :salience :kind :source-event-id :source-kind :received-at :as-of :entity-key)."
  (let* ((allowed (sensitivities-for kernel audience))
         (rows (sql-rows (kernel-db kernel)
                         "SELECT id,kind,source_event_id,source_kind,audience,sensitivity,entity_key,summary,salience,half_life_s,as_of,received_at FROM now_window WHERE state=?1 ORDER BY as_of DESC LIMIT ?2"
                         "active" *now-window-max-rows*))
         (scored '()))
    (dolist (r rows)
      (destructuring-bind (id kind src-id src-kind row-aud row-sens entity summary sal hl as-of received-at) r
        (when (%now-audience-visible-p allowed audience row-aud row-sens)
          (let ((decayed (now-decayed-salience sal hl as-of pass-at)))
            (when (>= decayed min-salience)
              (push (list :id id :summary summary :salience decayed :kind kind
                          :source-event-id src-id :source-kind src-kind
                          :received-at received-at :as-of as-of :entity-key entity)
                    scored))))))
    (let ((ordered (sort scored (lambda (a b)
                                  (let ((sa (getf a :salience)) (sb (getf b :salience)))
                                    (if (> (abs (- sa sb)) 1d-9)
                                        (> sa sb)
                                        (string> (getf a :as-of) (getf b :as-of))))))))
      (subseq ordered 0 (min limit (length ordered))))))

(defun %now-attribution (kind source-kind)
  (if (equal kind source-kind) kind (format nil "~a/~a" kind source-kind)))

(defun now-window-lines (kernel audience max &key (pass-at (now)))
  "Render visible Now-window signals for :stream within MAX tokens, as
(text tokens) rows, with arrival time and source attribution."
  (let ((kept '()) (used 0))
    (dolist (sig (now-visible-signals kernel audience :pass-at pass-at :limit 16 :min-salience 0.08d0) (nreverse kept))
      (let* ((at (getf sig :received-at))
             (stamp (or (ignore-errors (local-stamp kernel at)) (subseq at 0 (min 16 (length at)))))
             (attr (%now-attribution (getf sig :kind) (getf sig :source-kind)))
             (text (format nil "[~a · ~a] ~a" stamp attr (getf sig :summary)))
             (tokens (estimate-tokens text)))
        (when (<= (+ used tokens) max)
          (incf used tokens)
          (push (list text tokens) kept))))))

(defun %lane-match-terms (title question)
  (let ((words '()))
    (dolist (src (list title question))
      (when (stringp src)
        (dolist (raw (uiop:split-string (string-downcase (remove-if (lambda (c) (find c ".,;:!?()'\"")) src))))
          (when (>= (length raw) 5) (pushnew raw words :test #'equal)))))
    words))

(defun now-lane-feeder (kernel lane-id title question &key (signals nil signals-supplied-p) (pass-at (now)))
  "Compute F_now in [0.0, 1.0] for one active lane from the Now-window, and
return (values score receipt-plist-or-nil). Feeder only, never a rival ranker:
direct entity_key match uses full decayed salience; term overlap uses 0.85x."
  (let ((pool (if signals-supplied-p
                  signals
                  (now-visible-signals kernel "operator" :pass-at pass-at :limit 32 :min-salience 0.08d0)))
        (terms (%lane-match-terms title question))
        (best 0d0)
        (winner nil))
    (dolist (sig pool (values (max 0d0 (min 1d0 best)) winner))
      (let* ((sal (getf sig :salience))
             (contrib (cond ((and (stringp lane-id) (equal lane-id (getf sig :entity-key))) sal)
                            ((and terms (mentions-any-p (getf sig :summary) terms)) (* 0.85d0 sal))
                            (t 0d0))))
        (when (> contrib best)
          (setf best contrib winner sig))))))
