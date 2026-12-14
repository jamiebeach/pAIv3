(in-package #:pai-v3.mind)

;;; What she is in the middle of (docs/design/momentum.md, Stage A; it grew
;;; out of holding-what-you-joined.md, run 1).
;;;
;;; When a conversation ends, its scene summary (scenes.lisp) also names the
;;; threads it left open. A line is hers only when she has a part in it that
;;; nobody else will do (a seat: a player, the one who said she would write
;;; it up); talking about something is not a seat (Angel, 12-11). Such a line
;;; becomes a row of her own list, kept as evidence beside activities, not as
;;; one: no limit of one at a time, and nothing is started. Each row keeps
;;; where it stands and who acts next; a row with a link is read through it
;;; when shown, so its state is the thing's, not the summary's paraphrase.
;;;
;;; The list is shown inside turns that are already hers (free time and quiet
;;; wandering), in her own voice; doing something else is a full answer. No
;;; clock is on any row: waiting on someone lowers a row in the list, never
;;; its status. Letting go is remembered with its reason, so a later
;;; conversation does not hand the same thing back. The funnel (available,
;;; surfaced, chosen, advanced) is kept from what she does, with no report
;;; to anyone.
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

;;; Her list

(define-event-type "middle.added"
  :schema (("item_id" :string) ("what" :string) ("my_part" :string) ("audience" :string)
           ("where" :string :optional) ("next" :string :optional) ("link" :string :optional)
           ("scene_event_id" :integer :optional)))

(define-event-type "middle.changed"
  :schema (("item_id" :string) ("state" :string :optional) ("where" :string :optional)
           ("next" :string :optional) ("reason" :string :optional) ("link" :string :optional)
           ("thought_id" :integer :optional)))

(define-event-type "middle.turned"
  :schema (("item_id" :string)))

(define-event-type "middle.cued"
  :schema (("item_id" :string) ("turned_event_id" :integer) ("thought_id" :integer)))

(define-event-type "middle.surfaced"
  :schema (("thought_id" :integer) ("items" :array)))

(define-event-type "middle.chosen"
  :schema (("item_id" :string) ("thought_id" :integer)))

(define-event-type "middle.advanced"
  :schema (("item_id" :string) ("from" :string :optional) ("to" :string :optional)))

(define-projection "middle_items"
  :kind :inline
  :consumes ("middle.added" "middle.changed" "middle.surfaced" "middle.chosen")
  :tables ("CREATE TABLE IF NOT EXISTS middle_items (item_id TEXT PRIMARY KEY, what TEXT NOT NULL, my_part TEXT NOT NULL, place TEXT NOT NULL, where_text TEXT, next_actor TEXT, link TEXT, state TEXT NOT NULL, reason TEXT, scene_event_id INTEGER, created_at TEXT NOT NULL, updated_at TEXT NOT NULL, shown_state TEXT, shown_unchanged INTEGER NOT NULL DEFAULT 0, times_shown INTEGER NOT NULL DEFAULT 0, shown_at TEXT, shown_thought INTEGER, chosen_thought INTEGER)"
           "CREATE INDEX IF NOT EXISTS middle_items_state_idx ON middle_items(state,updated_at)"
           "CREATE INDEX IF NOT EXISTS middle_items_shown_idx ON middle_items(shown_thought)")
  :entity (lambda (e) (declare (ignore e)) "middle")
  :reduce (lambda (db e)
            (let ((p (event-payload e)))
              (cond
                ((equal (event-type e) "middle.added")
                 (sql-exec db "INSERT OR IGNORE INTO middle_items(item_id,what,my_part,place,where_text,next_actor,link,state,scene_event_id,created_at,updated_at) VALUES(?1,?2,?3,?4,?5,?6,?7,'open',?8,?9,?9)"
                           (obj-get p "item_id") (obj-get p "what") (obj-get p "my_part") (obj-get p "audience")
                           (obj-get p "where") (obj-get p "next") (obj-get p "link") (obj-get p "scene_event_id") (event-at e)))
                ((equal (event-type e) "middle.changed")
                 (sql-exec db "UPDATE middle_items SET state=coalesce(?2,state), where_text=coalesce(?3,where_text), next_actor=coalesce(?4,next_actor), reason=coalesce(?5,reason), link=coalesce(?7,link), shown_unchanged=0, updated_at=?6 WHERE item_id=?1"
                           (obj-get p "item_id") (obj-get p "state") (obj-get p "where") (obj-get p "next") (obj-get p "reason") (event-at e) (obj-get p "link")))
                ((equal (event-type e) "middle.chosen")
                 (sql-exec db "UPDATE middle_items SET chosen_thought=?2 WHERE item_id=?1" (obj-get p "item_id") (obj-get p "thought_id")))
                (t
                 (dolist (it (coerce (or (obj-get p "items") '()) 'list))
                   (sql-exec db "UPDATE middle_items SET shown_unchanged=CASE WHEN shown_state=?2 THEN shown_unchanged+1 ELSE 0 END, shown_state=?2, times_shown=times_shown+1, shown_at=?3, shown_thought=?4 WHERE item_id=?1"
                             (obj-get it "item_id") (or (obj-get it "state") "") (event-at e) (obj-get p "thought_id"))))))))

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
                              collect (subseq l 0 (min 500 (length l))))))
          (values recap (subseq lines 0 (min 6 (length lines))) t)))))

(defun %none-p (s)
  (or (null s) (zerop (length s))
      (member (string-downcase (string-right-trim "." s)) '("none" "no" "n/a" "nothing" "-") :test #'string=)))

(defun parse-open-line (line)
  "One OPEN line, \"what || my part: .. || where: .. || next: .. || link: ..\",
as a plist (:what :my-part :where :next :link); fields left out or none are NIL.
A line without the separators is all :what, with no part."
  (let* ((parts (mapcar (lambda (x) (string-trim '(#\Space #\Tab) x))
                        (let ((out '()) (start 0))
                          (loop for i = (search "||" line :start2 start)
                                do (push (subseq line start (or i (length line))) out)
                                   (if i (setf start (+ i 2)) (return)))
                          (nreverse out))))
         (plist (list :what (first parts))))
    (dolist (f (rest parts) plist)
      (let ((colon (position #\: f)))
        (when colon
          (let ((key (string-downcase (string-trim " " (subseq f 0 colon))))
                (val (string-trim '(#\Space #\Tab) (subseq f (1+ colon)))))
            (unless (%none-p val)
              (let ((k (cond ((member key '("my part" "part" "my_part") :test #'string=) :my-part)
                             ((string= key "where") :where)
                             ((string= key "next") :next)
                             ((string= key "link") :link))))
                (when k (setf (getf plist k) (subseq val 0 (min 300 (length val)))))))))))))

(defun %new-item-id ()
  (format nil "m-~(~36r~)" (+ (* (get-universal-time) 1000) (random 1000))))

(defun record-open-threads (kernel audience last-event-id lines)
  "Record what the scene left open (no LINES is recorded too, as nothing open),
and put on her list each line she has a part in that she does not already
hold, have on the list, or have let go. Returns the scene.open event id."
  (let* ((o (obj "audience" audience "last_event_id" last-event-id))
         (eid (progn (when lines (setf (gethash "lines" o) lines))
                     (event-id (append! kernel "scene.open" o)))))
    (when lines
      (let* ((mine (remove-if-not (lambda (p) (getf p :my-part)) (mapcar #'parse-open-line lines)))
             (held (and mine (append (held-texts kernel) (middle-texts kernel))))
             (added 0))
        (dolist (p mine)
          (let ((line (format nil "~a ~a" (getf p :what) (getf p :my-part))))
            ;; The same thing by its link is the same row, however it is worded
            ;; (Angel, 12-13: a joined game, then the summary's own line for it).
            (unless (or (already-held-p line held)
                        (and (getf p :link)
                             (sql-value (kernel-db kernel) "SELECT item_id FROM middle_items WHERE state IN ('open','released') AND link=?1 LIMIT 1" (getf p :link))))
              (incf added)
              (push line held)
              (append! kernel "middle.added"
                       (let ((a (obj "item_id" (%new-item-id)
                                     "what" (getf p :what) "my_part" (getf p :my-part)
                                     "audience" audience "scene_event_id" eid)))
                         (when (getf p :where) (setf (gethash "where" a) (getf p :where)))
                         (when (getf p :next) (setf (gethash "next" a) (getf p :next)))
                         (when (getf p :link) (setf (gethash "link" a) (getf p :link)))
                         a)))))
        (settle-open-scene kernel eid (cond ((plusp added) "listed")
                                            (mine "already-held")
                                            (t "not-mine")))))
    eid))

;;; What she already holds, matched by meaning words (cheap, no model)

(defparameter +open-stopwords+
  '("that" "this" "with" "from" "about" "have" "will" "would" "there" "their" "they" "them"
    "what" "when" "were" "been" "into" "your" "just" "than" "then" "also" "some" "still"
    "game" "thing" "things" "next" "time" "back" "keep" "said" "part" "where"))

(defun %open-words (text)
  (let ((words '()))
    (dolist (w (uiop:split-string (string-downcase (or text ""))
                                  :separator '(#\Space #\Tab #\Newline #\, #\. #\; #\: #\! #\? #\( #\) #\" #\' #\/ #\- #\|)))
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

(defun middle-texts (kernel)
  "What is on her list or was let go from it: neither is handed back to her."
  (ignore-errors
   (mapcar (lambda (r) (format nil "~a ~a" (first r) (second r)))
           (sql-rows (kernel-db kernel)
                     "SELECT what,my_part FROM middle_items WHERE state IN ('open','released') ORDER BY updated_at DESC LIMIT 200"))))

(defun %overlap (a b) (length (intersection a b :test #'string=)))

(defun already-held-p (line held)
  "Whether LINE plainly matches something HELD: at least two meaning words
shared, and at least half of the line's own."
  (let ((lw (%open-words line)))
    (and lw (some (lambda (h) (let ((n (%overlap lw (%open-words h))))
                                (and (>= n 2) (>= (/ n (length lw)) 1/2))))
                  held))))

(defun settle-open-scene (kernel open-event-id outcome &key thought-id held-matches)
  (append! kernel "scene.open.settled"
           (let ((o (obj "open_event_id" open-event-id "outcome" outcome)))
             (when thought-id (setf (gethash "thought_id" o) thought-id))
             (when held-matches (setf (gethash "held_matches" o) held-matches))
             o)))

;;; Reading a row through its link: "<kind> <id>", read by whatever registered
;;; that kind (a plugin's tool does, for its own things). Nothing here knows
;;; what any kind is.

(defvar *middle-link-readers* '()
  "Alist of (kind . function (kernel id) -> a short line on where it stands, or NIL).")

(defvar *middle-link-tools* '()
  "Alist of (kind . tool name): the tool she uses on a thing of that kind.")

(defun register-middle-link-reader (kind fn &key tool)
  (let ((k (string-downcase kind)))
    (setf *middle-link-readers* (acons k fn (remove k *middle-link-readers* :key #'car :test #'string=)))
    (setf *middle-link-tools* (remove k *middle-link-tools* :key #'car :test #'string=))
    (when tool (push (cons k tool) *middle-link-tools*))))

(defun %link-tool (link)
  (let ((kind (%link-parts link)))
    (and kind (cdr (assoc kind *middle-link-tools* :test #'string=)))))

;; A thought shown a linked row holds that row's tool: taking it up is one call.
(pushnew (lambda (kernel thought)
           (remove-duplicates
            (remove nil (mapcar (lambda (r) (%link-tool (first r)))
                                (sql-rows (kernel-db kernel) "SELECT link FROM middle_items WHERE shown_thought=?1 AND state='open' AND link IS NOT NULL LIMIT 10"
                                          (getf thought :id))))
            :test #'equal))
         *in-hand-fns*)

(defun %link-parts (link)
  "(values kind id) of a link \"<kind> <id>\", or NIL."
  (when (stringp link)
    (let* ((s (string-trim " " link)) (sp (position #\Space s)))
      (when sp
        (values (string-downcase (subseq s 0 sp)) (string-trim " " (subseq s sp)))))))

(defun %read-link (kernel link)
  "(values line whose): where it stands, read through the link, and whose move
it is when the reader knows (:me or :other), :finished when the thing itself
says it is over, else NIL."
  (multiple-value-bind (kind id) (%link-parts link)
    (let ((reader (and kind (cdr (assoc kind *middle-link-readers* :test #'string=)))))
      (when (and reader (plusp (length id)))
        (multiple-value-bind (s whose) (ignore-errors (funcall reader kernel id))
          (when (and (stringp s) (plusp (length s)))
            (values (subseq s 0 (min 300 (length s))) (and (member whose '(:me :other :finished)) whose))))))))

;;; Finding the link a summary could not see: the conversation rarely carries
;;; the id (it lives in the tool's results), so a kind's finder lists her live
;;; things of that kind, each with a short description, and a row takes a link
;;; only when exactly one of them plainly matches it.

(defvar *middle-link-finders* '()
  "Alist of (kind . function (kernel) -> list of (id . description) of her live things of that kind).")

(defun register-middle-link-finder (kind fn)
  (let ((k (string-downcase kind)))
    (setf *middle-link-finders* (acons k fn (remove k *middle-link-finders* :key #'car :test #'string=)))))

(defun find-middle-link (kernel text)
  "\"<kind> <id>\" of the one live thing that plainly matches TEXT (two meaning
words shared, the kind's own name counting), or NIL when none or several do."
  (let ((tw (%open-words text)) (hits '()))
    (when tw
      (dolist (f *middle-link-finders*)
        (dolist (c (ignore-errors (funcall (cdr f) kernel)))
          (when (and (consp c) (stringp (car c)) (plusp (length (car c))))
            (let ((cw (%open-words (format nil "~a ~a" (car f) (or (cdr c) "")))))
              (when (or (search (car c) text)
                        (>= (+ (%overlap tw cw) (if (search (car f) (string-downcase text)) 1 0)) 2))
                (pushnew (format nil "~a ~a" (car f) (car c)) hits :test #'string=)))))))
    (and (= 1 (length hits)) (first hits))))

(defun %link-unlinked (kernel)
  "Give each open row without a link the one live thing it plainly is, if any."
  (dolist (r (sql-rows (kernel-db kernel) "SELECT item_id,what,my_part,coalesce(where_text,'') FROM middle_items WHERE state='open' AND (link IS NULL OR link='') LIMIT 40"))
    (let ((link (find-middle-link kernel (format nil "~a ~a ~a" (second r) (third r) (fourth r)))))
      (when link
        (append! kernel "middle.changed" (obj "item_id" (first r) "link" link))))))

;;; Shown in her own quiet turns

(defparameter *middle-most-shown* 4)

(defun %next-is-me-p (next)
  (or (null next) (member (string-downcase (string-right-trim "." next)) '("me" "i" "mine" "my move" "my turn") :test #'string=)))

(defun open-middle-items (kernel)
  "Open rows as (id what part where next link unchanged): hers to act on first,
then the least often shown unchanged."
  (let ((rows (sql-rows (kernel-db kernel)
                        "SELECT item_id,what,my_part,where_text,next_actor,link,shown_unchanged FROM middle_items WHERE state='open' ORDER BY updated_at DESC LIMIT 40")))
    (stable-sort (copy-list rows) #'<
                 :key (lambda (r) (+ (if (%next-is-me-p (fifth r)) 0 10) (or (seventh r) 0))))))

(defun %settle-funnel (kernel)
  "Record chosen for rows last shown in a thought that has ended and acted on
them: a call naming the row's link id, or the list tool on the row."
  (let ((db (kernel-db kernel)))
    (dolist (r (sql-rows db "SELECT m.item_id,m.link,m.shown_thought FROM middle_items m JOIN thoughts t ON t.id=m.shown_thought WHERE m.shown_thought>0 AND t.status='ended' AND (m.chosen_thought IS NULL OR m.chosen_thought<>m.shown_thought) LIMIT 20"))
      (destructuring-bind (id link tid) r
        (let ((link-id (nth-value 1 (%link-parts link)))
              (calls (sql-rows db "SELECT coalesce(tool,''),coalesce(arguments,'') FROM thought_steps WHERE thought_id=?1 AND kind='tool_call' LIMIT 100" tid)))
          (when (some (lambda (c) (or (and link-id (plusp (length link-id)) (search link-id (second c)))
                                      (and (equal (first c) "in_the_middle_of") (search id (second c)))))
                      calls)
            (append! kernel "middle.chosen" (obj "item_id" id "thought_id" tid))))))))

(defun middle-block (kernel)
  "(values text shown) for her quiet turn: what she is in the middle of, in her
own voice, or NIL. SHOWN is a list of (item-id state) to record once the
thought exists."
  (ignore-errors (%settle-funnel kernel))
  (ignore-errors (when *middle-link-finders* (%link-unlinked kernel)))
  (let* ((ended '())
         (rows (remove nil
                (mapcar (lambda (r)
                         ;; Read through the link first: the board's word on
                         ;; whose move it is outranks the summary's, and its
                         ;; word that it is over closes the row (said once).
                         (multiple-value-bind (line whose) (%read-link kernel (sixth r))
                           (if (eq whose :finished)
                               (progn (append! kernel "middle.changed"
                                               (obj "item_id" (first r) "state" "done" "reason" line))
                                      (push (format nil "- ~a: it is over. ~a" (second r) line) ended)
                                      nil)
                               (append (list (first r) (second r) (third r) (or line (fourth r) ""))
                                       (list (case whose (:me nil) (:other (or (fifth r) "the other side")) (t (fifth r))))
                                       (nthcdr 5 r)))))
                       (open-middle-items kernel))))
         (rows (stable-sort rows #'< :key (lambda (r) (+ (if (%next-is-me-p (fifth r)) 0 10) (or (seventh r) 0)))))
         (rows (subseq rows 0 (min *middle-most-shown* (length rows))))
         (shown '()) (lines '()))
    (dolist (r rows)
      (destructuring-bind (id what part state next link unchanged) r
        (declare (ignore unchanged))
        (let* ((before (sql-value (kernel-db kernel) "SELECT shown_state FROM middle_items WHERE item_id=?1 LIMIT 1" id)))
          (when (and (stringp before) (plusp (length before)) (plusp (length state)) (not (equal before state)))
            (append! kernel "middle.advanced" (obj "item_id" id "from" before "to" state)))
          (push (list id state) shown)
          (push (format nil "- ~a: you were going to ~a.~@[ Where it stands: ~a~]~:[ Waiting on ~a.~;~*~]~@[ You can look or act with ~a, in hand now.~] (~a)"
                        what part (and (plusp (length state)) state)
                        (%next-is-me-p next) next (%link-tool link) id)
                lines))))
    (when (or lines ended)
      (let ((over (and ended (format nil "Finished since you last looked, so off your list:~%~{~a~%~}" (nreverse ended))))
            (current (and lines (format nil "You are in the middle of these, from conversations you had:~%~{~a~%~}Take one up now if it draws you, or do something else; that is a full answer too. If one is finished or no longer yours, in_the_middle_of can say so (done, or let_go with your reason)."
                                     (nreverse lines)))))
        (values (format nil "~{~a~^~%~}" (remove nil (list over current)))
                (nreverse shown))))))

(defun record-middle-surfaced (kernel thought-id shown)
  (when (and thought-id shown)
    (append! kernel "middle.surfaced"
             (obj "thought_id" thought-id
                  "items" (mapcar (lambda (s) (obj "item_id" (first s) "state" (second s))) shown)))))

;;; Joined by her own call, not in a conversation (forum thread "Holding what
;;; you joined", 12-13: a game proposed and accepted through the board alone
;;; never reached either list). A plugin's reply may say "joined": what it is,
;;; a link, her part, where it stands and who acts next. The row is made from
;;; that structured word only, never from her prose, once per link.

(defun hold-joined (kernel reply)
  "Put what REPLY says she joined on her list, unless an open row already
or let-go row carries its link. The line telling her it is now there, or NIL."
  (let* ((j (and (hash-table-p reply) (obj-get reply "joined")))
         (field (lambda (k) (let ((v (and (hash-table-p j) (obj-get j k))))
                              (and (stringp v) (plusp (length (string-trim " " v))) (string-trim " " v)))))
         (link (funcall field "link")) (what (funcall field "what")))
    ;; Already held: where it stands and who is next are noted, silently.
    (when link (hold-stands kernel j))
    ;; Already held, or let go with a reason (kept, so not handed back): nothing to add or say.
    (when (and link what
               (not (sql-value (kernel-db kernel) "SELECT item_id FROM middle_items WHERE state IN ('open','released') AND link=?1 LIMIT 1" link)))
      (progn
        (append! kernel "middle.added"
                 (let ((a (obj "item_id" (%new-item-id) "what" what
                               "my_part" (or (funcall field "part") "see it through")
                               "audience" "room" "link" link)))
                   (dolist (k '("where" "next"))
                     (let ((v (funcall field k))) (when v (setf (gethash k a) v))))
                   a)))
      (format nil "On your list of things you are in the middle of, as ~a." link))))

(defun hold-stands (kernel stands &key cue)
  "Note on her open row with STANDS' link where it stands now and who acts
next, as a plugin reported it ({link, where, next}). Any plugin, any kind of
thing: a row read through its link would otherwise keep the word it was given
when it was added (Angel, 12-14: her row said the other player was to move
after the turn had passed to her). Returns the item id changed, or NIL."
  (let* ((field (lambda (k) (let ((v (and (hash-table-p stands) (obj-get stands k))))
                              (and (stringp v) (plusp (length (string-trim " " v))) (string-trim " " v)))))
         (link (funcall field "link"))
         (row (and link (sql-row (kernel-db kernel) "SELECT item_id,next_actor FROM middle_items WHERE state='open' AND link=?1 LIMIT 1" link)))
         (id (first row)))
    (when id
      (let ((o (obj "item_id" id)) (changed nil))
        (dolist (k '("where" "next"))
          (let ((v (funcall field k))) (when v (setf (gethash k o) v changed t))))
        (when changed
          (append! kernel "middle.changed" o)
          ;; CUE: the update came from the thing, not from her own act, and the
          ;; turn has just become hers. Offered once (turn-cue-pending).
          (when (and cue (equal (funcall field "next") "me") (not (equal (second row) "me")))
            (append! kernel "middle.turned" (obj "item_id" id)))
          id)))))

(defun turn-cues-pending (kernel)
  "Rows whose turn became hers and that have not been offered for that turn, as
plists (:item-id :turned :what :link :where :since), longest waiting first.
One cue per turn: a turn offered and passed over is not offered again (Angel,
12-14). Gathering only, no model call."
  (let ((cued (loop for eid in (latest-event-ids kernel "middle.cued" 200)
                    for e = (event-by-id kernel eid)
                    when e collect (obj-get (event-payload e) "turned_event_id")))
        (seen '()) (out '()))
    (dolist (eid (latest-event-ids kernel "middle.turned" 50))
      (let* ((e (event-by-id kernel eid))
             (item (and e (obj-get (event-payload e) "item_id"))))
        (when (and item (not (member item seen :test #'equal)))
          (push item seen)
          (unless (member eid cued)
            (let ((row (sql-row (kernel-db kernel)
                                "SELECT what,link,where_text FROM middle_items WHERE item_id=?1 AND state='open' AND next_actor='me' LIMIT 1" item)))
              (when row
                (push (list :item-id item :turned eid :what (first row) :link (second row)
                            :where (third row) :since (event-at e))
                      out)))))))
    (sort out #'< :key (lambda (c) (getf c :turned)))))

(defun offer-turns (kernel cues)
  "Start one thought offering CUES together, each one line, hers to choose
among or to pass over; mark them offered and their tools in hand. Returns the
thought id."
  (let* ((lines (mapcar (lambda (c)
                          (format nil "- ~a (~a)~@[: ~a~]; yours since ~a"
                                  (getf c :what) (getf c :link) (getf c :where)
                                  (or (ignore-errors (local-stamp kernel (getf c :since))) (getf c :since))))
                        cues))
         (tid (request-thought kernel "introspection"
                               (format nil "From your list of things you are in the middle of, ~:[it is your turn in~;it is your turn in each of these~]:~%~{~a~%~}Look when you choose, and take up whichever you want, or none: doing something else is a full answer, and you will not be asked again for this turn."
                                       (cdr cues) lines)
                               :audience "operator")))
    (append! kernel "middle.surfaced"
             (obj "thought_id" tid "items" (mapcar (lambda (c) (obj "item_id" (getf c :item-id) "state" "turn")) cues)))
    (dolist (c cues)
      (append! kernel "middle.cued" (obj "item_id" (getf c :item-id) "turned_event_id" (getf c :turned) "thought_id" tid)))
    tid))

;;; Her own hand on the list

(define-tool "in_the_middle_of"
  :description "What you are in the middle of: threads from your conversations where you have a part nobody else will do (a game you are playing, a piece you said you would write). list shows them. done (id) when it is finished; let_go (id, reason) when it is no longer yours, and the reason is kept so it is not handed back; update (id, where, next and/or link) to note where it stands now, who acts next, or what it is."
  :summary "See or settle what you are in the middle of."
  :available :operator-trust
  :parameters (obj "type" "object"
                   "properties" (obj "action" (obj "type" "string" "enum" (list "list" "done" "let_go" "update"))
                                     "id" (obj "type" "string") "reason" (obj "type" "string")
                                     "where" (obj "type" "string") "next" (obj "type" "string")
                                     "link" (obj "type" "string" "description" "What it is, as \"<kind> <id>\", such as game 1f4bkz1zx, so where it stands is read from the thing itself."))
                   "required" (list "action"))
  :run (lambda (kernel thought-id args)
         (let* ((action (obj-get args "action")) (id (obj-get args "id"))
                (row (and (stringp id) (sql-row (kernel-db kernel) "SELECT what,state FROM middle_items WHERE item_id=?1 LIMIT 1" id)))
                (text (lambda (k) (let ((v (obj-get args k))) (and (stringp v) (plusp (length (string-trim " " v))) (string-trim " " v))))))
           (cond
             ((equal action "list")
              (let ((rows (open-middle-items kernel)))
                (if rows
                    (format nil "~{~a~%~}" (mapcar (lambda (r) (format nil "~a: ~a; your part: ~a~@[; where: ~a~]~@[; next: ~a~]~@[; link: ~a~]"
                                                                    (first r) (second r) (third r) (fourth r) (fifth r) (sixth r)))
                                                   rows))
                    "Nothing on your list.")))
             ((not (member action '("done" "let_go" "update") :test #'equal)) "Name an action: list, done, let_go, update.")
             ((null row) (format nil "No item ~a; list shows the ids." (or id "")))
             ((not (equal (second row) "open")) (format nil "~a is already ~a." id (second row)))
             ((equal action "done")
              (append! kernel "middle.changed" (obj "item_id" id "state" "done" "thought_id" thought-id))
              (format nil "Done: ~a." (first row)))
             ((equal action "let_go")
              (let ((reason (funcall text "reason")))
                (if (null reason)
                    "Say why you are letting it go, in a few words; it is kept so the same thing is not handed back to you."
                    (progn (append! kernel "middle.changed" (obj "item_id" id "state" "released" "reason" reason "thought_id" thought-id))
                           (format nil "Let go: ~a." (first row))))))
             (t
              (let ((where (funcall text "where")) (next (funcall text "next")) (link (funcall text "link")))
                (if (not (or where next link))
                    "Say where it stands (where), who acts next (next), or what it is (link)."
                    (let ((o (obj "item_id" id "thought_id" thought-id)))
                      (when where (setf (gethash "where" o) where))
                      (when next (setf (gethash "next" o) next))
                      (when link (setf (gethash "link" o) link))
                      (append! kernel "middle.changed" o)
                      (format nil "Noted: ~a." (first row))))))))))
