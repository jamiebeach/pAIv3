(in-package #:pai-v3.mind)

;;; Holding what you joined (docs/design/holding-what-you-joined.md, run 1).
;;;
;;; When a conversation ends, its scene summary (scenes.lisp) also names the
;;; threads left open that she is in the middle of: things she joined,
;;; started or promised that the conversation did not finish. No categories:
;;; a game, a joint piece of work and a promise are all one plain line. Each
;;; finished conversation records exactly one of: nothing open, open lines all
;;; already held, or offered to her (once, in a private thought of hers, where
;;; she holds each or lets it go). Nothing here runs on a clock or knows what
;;; any activity is.
;;;
;;; What she already holds is matched here, on her side, never passed into the
;;; summary call: a room conversation's summary goes back to the room, and her
;;; held items include the operator's carried things (Dagney, 2026-12-11).

(define-event-type "scene.open"
  :schema (("audience" :string) ("last_event_id" :integer) ("lines" :array :optional)))

(define-event-type "scene.open.settled"
  :schema (("open_event_id" :integer) ("outcome" :string)
           ("thought_id" :integer :optional) ("held_matches" :array :optional)))

(define-projection "scene_open"
  :kind :inline
  :consumes ("scene.open" "scene.open.settled")
  :tables ("CREATE TABLE IF NOT EXISTS scene_open (event_id INTEGER PRIMARY KEY, audience TEXT NOT NULL, last_event_id INTEGER NOT NULL, lines TEXT NOT NULL, state TEXT NOT NULL, thought_id INTEGER, at TEXT NOT NULL, settled_at TEXT)"
           "CREATE INDEX IF NOT EXISTS scene_open_state_idx ON scene_open(state,event_id)")
  :entity (lambda (e) (let ((p (event-payload e))) (or (obj-get p "audience") (format nil "~a" (obj-get p "open_event_id")))))
  :reduce (lambda (db e)
            (let ((p (event-payload e)))
              (if (equal (event-type e) "scene.open")
                  (let ((lines (coerce (or (obj-get p "lines") '()) 'list)))
                    (sql-exec db "INSERT INTO scene_open(event_id,audience,last_event_id,lines,state,at) VALUES(?1,?2,?3,?4,?5,?6)"
                              (event-id e) (obj-get p "audience") (obj-get p "last_event_id")
                              (json-encode lines) (if lines "open" "none") (event-at e)))
                  (sql-exec db "UPDATE scene_open SET state=?1, thought_id=?2, settled_at=?3 WHERE event_id=?4"
                            (obj-get p "outcome") (obj-get p "thought_id") (event-at e) (obj-get p "open_event_id"))))))

;;; The noticing lives in the scene summary's own instruction (scenes.lisp,
;;; +open-threads-instruction+); this splits its answer.

(defun split-recap-and-open (text)
  "TEXT from the summary call -> (values recap open-lines found-p). Without an
OPEN: line the whole text is the recap and nothing is recorded as open."
  (let* ((s (or text ""))
         (at (let ((pos nil) (start 0))
               (loop for i = (search "OPEN:" s :start2 start)
                     while i
                     do (when (or (zerop i) (member (char s (1- i)) '(#\Newline #\Return))) (setf pos i))
                        (setf start (1+ i)))
               pos)))
    (if (null at)
        (values (string-trim '(#\Space #\Newline #\Tab #\Return) s) nil nil)
        (let* ((recap (string-trim '(#\Space #\Newline #\Tab #\Return) (subseq s 0 at)))
               (rest (subseq s (+ at 5)))
               (lines (loop for raw in (uiop:split-string rest :separator '(#\Newline))
                            for l = (string-trim '(#\Space #\Tab #\Return #\- #\* #\•) raw)
                            when (and (plusp (length l))
                                      (not (string-equal (string-right-trim "." l) "none")))
                              collect (subseq l 0 (min 300 (length l))))))
          (values recap (subseq lines 0 (min 6 (length lines))) t)))))

(defun record-open-threads (kernel audience last-event-id lines)
  "Record what the scene left open; no LINES is recorded too, as nothing open."
  (let ((o (obj "audience" audience "last_event_id" last-event-id)))
    (when lines (setf (gethash "lines" o) lines))
    (append! kernel "scene.open" o)))

;;; What she already holds, matched by meaning words (cheap, no model)

(defparameter +open-stopwords+
  '("that" "this" "with" "from" "about" "have" "will" "would" "there" "their" "they" "them"
    "what" "when" "were" "been" "into" "your" "just" "than" "then" "also" "some" "still"
    "game" "thing" "things" "next" "time" "back" "keep" "said"))

(defun %open-words (text)
  (let ((words '()))
    (dolist (w (uiop:split-string (string-downcase (or text ""))
                                  :separator '(#\Space #\Tab #\Newline #\, #\. #\; #\: #\! #\? #\( #\) #\" #\' #\/ #\-)))
      (when (and (> (length w) 3) (not (member w +open-stopwords+ :test #'string=)))
        (pushnew w words :test #'string=)))
    words))

(defun held-texts (kernel)
  "Plain lines for what she already holds: intentions, activities, carried
items and docket work. Each source is read only if present."
  (let ((db (kernel-db kernel)))
    (flet ((q (sql &rest args) (ignore-errors (mapcar #'first (apply #'sql-rows db sql args)))))
      (append (q "SELECT label || ': ' || text FROM intentions WHERE status='open' LIMIT 50")
              (q "SELECT intention FROM activities WHERE state IN ('active','paused') LIMIT 20")
              (q "SELECT what FROM carried_items WHERE state='open' LIMIT 50")
              (q "SELECT title FROM docket_items WHERE state IN ('active','waiting') LIMIT 30")))))

(defun %overlap (a b) (length (intersection a b :test #'string=)))

(defun already-held-p (line held)
  "Whether LINE plainly matches something HELD: at least two meaning words
shared, and at least half of the line's own."
  (let ((lw (%open-words line)))
    (and lw (some (lambda (h) (let ((n (%overlap lw (%open-words h))))
                                (and (>= n 2) (>= (/ n (length lw)) 1/2))))
                  held))))

(defun related-held (lines held &key (limit 5))
  "Held items sharing any meaning word with LINES, for her to see beside them."
  (let ((lw (reduce #'union (mapcar #'%open-words lines) :initial-value '())))
    (let ((r (remove-if-not (lambda (h) (plusp (%overlap lw (%open-words h)))) held)))
      (subseq r 0 (min limit (length r))))))

(defun open-scenes (kernel &key (limit 3))
  "Open, unsettled scenes as (event-id audience lines)."
  (mapcar (lambda (r) (list (first r) (second r) (coerce (or (ignore-errors (json-parse (third r))) '()) 'list)))
          (sql-rows (kernel-db kernel) "SELECT event_id,audience,lines FROM scene_open WHERE state='open' ORDER BY event_id LIMIT ?1" limit)))

(defun open-threads-prompt (audience lines related)
  (format nil "A conversation ~a has finished, and these threads in it look open, things you were in the middle of:~%~{- ~a~%~}~@[~%What you already hold that may be related:~%~{- ~a~%~}~]~%For each, hold it or let it go. Letting go is a complete answer. To hold something you share with someone, remember_to anchored on that person works best (about: their name; do: what you mean to do). For something you are doing over several sittings, an activity. Say plainly what you decided for each, and why if it matters."
          (cond ((equal audience "operator") "with the operator")
                ((room-audience-p audience) "in the shared room")
                ((peer-audience-p audience) "with a crewmate")
                (t "you were in"))
          lines related))

(defun settle-open-scene (kernel open-event-id outcome &key thought-id held-matches)
  (append! kernel "scene.open.settled"
           (let ((o (obj "open_event_id" open-event-id "outcome" outcome)))
             (when thought-id (setf (gethash "thought_id" o) thought-id))
             (when held-matches (setf (gethash "held_matches" o) held-matches))
             o)))
