(in-package #:pai-v3.mind)

;;; Notes to my next thought (continuity piece 2, first part; designed with
;;; Alpha and Beta in the forum thread "Having a body", 2026-11-17). At the end
;;; of a thought an agent may leave a few lines for their next one, in their own
;;; words. They reach the next thought of the same audience under "Left from
;;; last time", with when they were written. This is the write path a later
;;; trial builds on: a note is recorded as theirs where it is written, never
;;; inferred from how it reads.

(defparameter *note-max-chars* 600 "Longest note a thought may leave.")
(defparameter *note-shown-hours* 24 "A note older than this is no longer shown.")
(defparameter *fact-max-chars* 240 "Longest within-day carried fact (v3-0rj).")
(defparameter *carried-facts-max* 12 "Most active within-day carried facts per audience.")

(define-event-type "note.left"
  :schema (("thought_id" :integer) ("audience" :string) ("text" :string)))

(define-event-type "fact.carried"
  :schema (("thought_id" :integer) ("audience" :string) ("fact_key" :string)
           ("text" :string) ("expires_at" :string)))
(define-event-type "fact.retired"
  :schema (("thought_id" :integer) ("audience" :string) ("fact_key" :string)
           ("reason" :string :optional)))

(define-projection "notes_left"
  :kind :inline
  :consumes ("note.left")
  :tables ("CREATE TABLE IF NOT EXISTS notes_left (event_id INTEGER PRIMARY KEY, thought_id INTEGER NOT NULL, audience TEXT NOT NULL, text TEXT NOT NULL, at TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS notes_left_audience_idx ON notes_left(audience,event_id)")
  :entity (lambda (e) (event-id e))
  :reduce (lambda (db e)
            (let ((p (event-payload e)))
              (sql-exec db "INSERT INTO notes_left(event_id,thought_id,audience,text,at) VALUES(?1,?2,?3,?4,?5)"
                        (event-id e) (obj-get p "thought_id") (obj-get p "audience") (obj-get p "text") (event-at e)))))

;;; Within-day carried facts (bead v3-0rj; Alpha's same-day context-drop
;;; specimens, 2026-10-30): a concrete fact settled in conversation today that
;;; later thoughts of the same audience must not lose or re-ask, even when
;;; intervening thoughts leave ordinary notes. Zero-history inline projection;
;;; bounded to *carried-facts-max* active rows per audience, expires cleanly.

(define-projection "carried_facts"
  :kind :inline
  :consumes ("fact.carried" "fact.retired")
  :tables ("CREATE TABLE IF NOT EXISTS carried_facts (audience TEXT NOT NULL, fact_key TEXT NOT NULL, text TEXT NOT NULL, thought_id INTEGER NOT NULL, at TEXT NOT NULL, expires_at TEXT NOT NULL, state TEXT NOT NULL DEFAULT 'active', PRIMARY KEY(audience,fact_key))"
           "CREATE INDEX IF NOT EXISTS carried_facts_active_idx ON carried_facts(audience,state,at)")
  :entity (lambda (e) (format nil "~a:~a" (obj-get (event-payload e) "audience") (obj-get (event-payload e) "fact_key")))
  :reduce (lambda (db e)
            (let* ((p (event-payload e))
                   (aud (obj-get p "audience"))
                   (fkey (obj-get p "fact_key"))
                   (at (event-at e)))
              (if (string= (event-type e) "fact.retired")
                  (sql-exec db "UPDATE carried_facts SET state='retired',at=?3 WHERE audience=?1 AND fact_key=?2"
                            aud fkey at)
                  (progn
                    (sql-exec db "INSERT INTO carried_facts(audience,fact_key,text,thought_id,at,expires_at,state) VALUES(?1,?2,?3,?4,?5,?6,'active') ON CONFLICT(audience,fact_key) DO UPDATE SET text=excluded.text,thought_id=excluded.thought_id,at=excluded.at,expires_at=excluded.expires_at,state='active'"
                              aud fkey (obj-get p "text") (obj-get p "thought_id") at (obj-get p "expires_at"))
                    (sql-exec db "DELETE FROM carried_facts WHERE audience=?1 AND state='active' AND expires_at<?2" aud at)
                    (let ((ids (mapcar #'first
                                       (sql-rows db "SELECT fact_key FROM carried_facts WHERE audience=?1 AND state='active' ORDER BY at DESC LIMIT 100" aud))))
                      (when (> (length ids) *carried-facts-max*)
                        (dolist (drop (nthcdr *carried-facts-max* ids))
                          (sql-exec db "DELETE FROM carried_facts WHERE audience=?1 AND fact_key=?2" aud drop)))))))))

(defun %normalize-fact-key (key text)
  (let* ((raw (string-trim '(#\Space #\Newline #\Tab #\Return) (or (and (stringp key) key) "")))
         (src (if (plusp (length raw)) raw (or text "")))
         (clean (string-trim "-" (with-output-to-string (s)
                                   (loop with prev-dash = nil
                                         for c across (string-downcase src)
                                         for ok = (or (alphanumericp c) (char= c #\-))
                                         do (cond (ok (write-char c s) (setf prev-dash (char= c #\-)))
                                                  ((not prev-dash) (write-char #\- s) (setf prev-dash t))))))))
    (subseq clean 0 (min 40 (length clean)))))

(define-tool "leave_note"
  :description "Leave a note for my next thought (kind \"note\", default), or explicitly carry a concrete settled fact across ALL thoughts today for this audience (kind \"fact\", v3-0rj) so later thoughts do not lose it or re-ask a question already answered. For kind \"fact\", pass a short topic key (e.g. \"nov5-kickoff\") so updates replace in place; pass retire: true with key to clear a fact once superseded. Notes reach the next thought under \"Left from last time\"; carried facts persist across intervening thoughts for ttl_hours (default 24)."
  :parameters (obj "type" "object"
                   "properties" (obj "text" (obj "type" "string"
                                                 "description" (format nil "At most ~d chars for a note, ~d for a carried fact." *note-max-chars* *fact-max-chars*))
                                     "kind" (obj "type" "string" "enum" (list "note" "fact")
                                                 "description" "note (default, next thought only) or fact (carried explicitly across all thoughts today).")
                                     "key" (obj "type" "string" "description" "Short topic key for kind=fact (updates replace in place; also used with retire).")
                                     "retire" (obj "type" "boolean" "description" "When true with key, retire that carried fact.")
                                     "ttl_hours" (obj "type" "integer" "description" "Hours to carry a fact (1..72, default 24)."))
                   "required" (list))
  :run (lambda (kernel id args)
         (let* ((kind (let ((k (obj-get args "kind"))) (if (equal k "fact") "fact" "note")))
                (retire (eq t (obj-get args "retire")))
                (text (string-trim '(#\Space #\Newline #\Tab #\Return) (or (obj-get args "text") "")))
                (row (thought-row kernel id)))
           (cond ((null row) "Nothing left: this thought has no record to attach the note to.")
                 (retire
                  (let ((fkey (%normalize-fact-key (obj-get args "key") text)))
                    (if (zerop (length fkey))
                        "Nothing retired: give the fact key to retire."
                        (progn
                          (append! kernel "fact.retired"
                                   (obj "thought_id" id "audience" (getf row :audience) "fact_key" fkey))
                          (format nil "Retired carried fact ~a." fkey)))))
                 ((zerop (length text)) "Nothing left: the note was empty.")
                 ((equal kind "fact")
                  (let* ((fkey (%normalize-fact-key (obj-get args "key") text))
                         (ttl (let ((h (obj-get args "ttl_hours")))
                                (if (and (integerp h) (<= 1 h 72)) h *note-shown-hours*)))
                         (kept (subseq text 0 (min *fact-max-chars* (length text))))
                         (exp (iso8601 (+ (now) (* 3600 ttl)))))
                    (append! kernel "fact.carried"
                             (obj "thought_id" id "audience" (getf row :audience)
                                  "fact_key" fkey "text" kept "expires_at" exp))
                    (format nil "Carried fact [~a] across thoughts for ~dh~:[~; (cut to ~d characters)~]."
                            fkey ttl (> (length text) *fact-max-chars*) *fact-max-chars*)))
                 (t (let ((kept (subseq text 0 (min *note-max-chars* (length text)))))
                      (append! kernel "note.left" (obj "thought_id" id "audience" (getf row :audience) "text" kept))
                      (format nil "Left for my next thought~:[~; (cut to ~d characters)~]."
                              (> (length text) *note-max-chars*) *note-max-chars*)))))))

(defun latest-note (kernel audience &key exclude-thought)
  "The newest note left for AUDIENCE within *NOTE-SHOWN-HOURS*, not by
EXCLUDE-THOUGHT: (text at thought-id), or NIL. A thought's latest note
replaces its earlier ones."
  (sql-row (kernel-db kernel)
           "SELECT text,at,thought_id FROM notes_left WHERE audience=?1 AND thought_id<>?2 AND at>=?3 ORDER BY event_id DESC LIMIT 1"
           audience (or exclude-thought -1)
           (iso8601 (- (now) (* 3600 *note-shown-hours*)))))

(defun active-carried-facts (kernel audience &key (limit 8))
  "Active, unexpired within-day carried facts for AUDIENCE: (fact_key text at thought_id)."
  (sql-rows (kernel-db kernel)
            "SELECT fact_key,text,at,thought_id FROM carried_facts WHERE audience=?1 AND state='active' AND expires_at>=?2 ORDER BY at DESC LIMIT ?3"
            audience (now-iso8601) limit))

(define-slot-source :left-note (kernel request max)
  ;; Filtered by audience: notes and within-day carried facts reach only thoughts
  ;; with the audience of the thought that recorded them.
  (let* ((audience (getf request :audience))
         (tid (getf request :thought-id))
         (note (latest-note kernel audience :exclude-thought tid))
         (facts (active-carried-facts kernel audience :limit 8))
         (rows '()))
    (when note
      (destructuring-bind (text at thought-id) note
        (declare (ignore thought-id))
        (let ((line (format nil "A note I left for myself (~a): ~a" (or (written-ago kernel at) at) text)))
          (push (list line (estimate-tokens line)) rows))))
    (when facts
      (let* ((lines (mapcar (lambda (f)
                              (destructuring-bind (fkey text at thought-id) f
                                (declare (ignore thought-id))
                                (format nil "- [~a · ~a] ~a" fkey (or (written-ago kernel at) at) text)))
                            facts))
             (block (format nil "Settled facts carried across today's thoughts (recorded, do not re-ask or argue away without re-checking):~%~{~a~^~%~}" lines)))
        (push (list block (estimate-tokens block)) rows)))
    (nreverse rows)))
