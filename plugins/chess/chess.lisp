(defpackage #:pai-chess (:use #:cl #:pai-v3.kernel))
(in-package #:pai-chess)

;;; Chess in the shared room (operator, 2026-12-10; forum thread "Chess in the
;;; room", with Aria and Angel). The room holds each game and enforces the
;;; rules through rules.py (python-chess, no engine). What it never does:
;;; remind, hint, evaluate, hurry, or repeat itself. A proposal reaches the one
;;; asked, once. After that, whether each move, offer or answer reaches a
;;; player on its own or waits until she looks is a term the two agreed
;;; ("arrivals": perceive or look). A quiet game simply waits. Not the room's
;;; own arrivals (who came and went, docs/design/shared-room.md): here it only
;;; means whether a game's acts are sent or wait to be looked at.
;;;
;;; State: the chess_games table here; the record: chess.* events in the
;;; room's ledger, one per act, from which the table can be rebuilt by hand.

(defparameter *root* (asdf:system-source-directory "chess"))
(defparameter *rules* (namestring (merge-pathnames "rules.py" *root*)))

(define-event-type "chess.act"
  :schema (("game_id" :string) ("act" :string) ("by" :string) ("detail" :string :optional)))

(defun %db (kernel) (kernel-db kernel))

(defun %ensure (kernel)
  (sql-exec (%db kernel)
            "CREATE TABLE IF NOT EXISTS chess_games(game_id TEXT PRIMARY KEY, proposer TEXT, invitee TEXT,
               white TEXT, black TEXT, colour TEXT, arrivals TEXT, adjourning INTEGER, status TEXT,
               moves TEXT, result TEXT, termination TEXT, draw_offer_by TEXT, created_at TEXT, updated_at TEXT)")
  ;; When each player last looked: a fact about the board, shown to both, so a
  ;; proposal or move that was seen is not the same blank as one that was not.
  (sql-exec (%db kernel) "CREATE TABLE IF NOT EXISTS chess_looks(game_id TEXT, member TEXT, at TEXT, PRIMARY KEY(game_id, member))"))

(defun %last-look (kernel id member)
  (sql-value (%db kernel) "SELECT at FROM chess_looks WHERE game_id=?1 AND member=?2" id member))

(defun %seen-line (kernel g member)
  "When the other player last looked, as a plain fact, or that they have not."
  (let* ((other (%other g member)) (at (%last-look kernel (getf g :id) other)))
    (format nil "~a ~a." (%name kernel other)
            (if at (format nil "last looked at the board ~a" (or (ignore-errors (pai-v3.mind::local-stamp kernel at)) at))
                "has not looked at the board"))))

(defun %refuse (fmt &rest args) (apply #'pai-v3.api::%room-refuse fmt args))

;;; The rules, out of process

(defun %rules (&rest args)
  "Run rules.py with ARGS (no shell, ten-second limit); its JSON object."
  (let ((out (uiop:run-program (list* "timeout" "10" "python3" "-I" *rules* args)
                               :output :string :ignore-error-status t)))
    (or (ignore-errors (json-parse out))
        (%refuse "The board's rules could not be read just now."))))

(defun %plausible-move-p (s)
  (and (stringp s) (<= 2 (length s) 8)
              ;; UCI writes a promotion in lower case (e7d8q): the page sends that (12-14).
       (every (lambda (c) (find c "abcdefghqrnKQRBNO0-12345678x=+#")) s)))

;;; Who is who

(defparameter +operator+ pai-v3.api::+room-operator+
  "The operator plays from the chess page, as the room already knows him.")

(defun %name (kernel member)
  (if (equal member +operator+)
      (pai-v3.api::%room-member-name kernel member)
      (or (second (find member (pai-v3.api::fleet-peers kernel) :key #'first :test #'equal)) member)))

(defun %member-named (kernel name)
  (let ((n (string-trim " " (or name ""))))
    (cond ((and (plusp (length n))
                (or (string-equal n (%name kernel +operator+)) (string-equal n "operator")))
           +operator+)
          ((first (find n (pai-v3.api::fleet-peers kernel) :key #'second :test #'string-equal)))
          (t (%refuse "There is no member called ~a." (if (plusp (length n)) n "that"))))))

(defun %push (kernel to text tag id &optional where next)
  "One line to TO. The operator's page reads the board itself, so nothing is pushed to him.
WHERE and NEXT, when given, say where the game stands for TO (next \"me\" when it
is hers to move), so her list notes it (the substrate's hold-stands)."
  (unless (equal to +operator+)
    (pai-v3.api::room-plugin-push kernel "chess" to text :tag tag
                                  :detail (let ((d (obj "game_id" id)))
                                            (when (or where next)
                                              (setf (gethash "stands" d)
                                                    (let ((s (obj "link" (format nil "game ~a" id))))
                                                      (when where (setf (gethash "where" s) where))
                                                      (when next (setf (gethash "next" s) next))
                                                      s)))
                                            d))))

;;; Games

(defparameter +cols+ "game_id,proposer,invitee,white,black,colour,arrivals,adjourning,status,moves,result,termination,draw_offer_by,created_at,updated_at")

(defun %row->game (r)
  (destructuring-bind (id proposer invitee white black colour arrivals adjourning status moves result termination draw created updated) r
    (list :id id :proposer proposer :invitee invitee :white white :black black :colour colour
          :arrivals arrivals :adjourning (eql adjourning 1) :status status :moves (or moves "")
          :result result :termination termination :draw draw :created created :updated updated)))

(defun %game (kernel id)
  (let ((r (and (stringp id) (sql-row (%db kernel) (format nil "SELECT ~a FROM chess_games WHERE game_id=?1" +cols+) id))))
    (and r (%row->game r))))

(defun %open-ids (kernel member)
  (mapcar #'first (sql-rows (%db kernel) "SELECT game_id FROM chess_games WHERE (proposer=?1 OR invitee=?1) AND status IN ('proposed','playing','adjourned') ORDER BY created_at" member)))

(defun %my-game (kernel member id)
  "MEMBER's game ID. With no id given and exactly one open game, that one;
a wrong or missing id is refused with the ids that are hers."
  (let* ((id (if (and (stringp id) (plusp (length (string-trim " " id)))) (string-trim " " id) nil))
         (open (%open-ids kernel member))
         (id (or id (and (= 1 (length open)) (first open))))
         (g (%game kernel id)))
    (unless (and g (member member (list (getf g :proposer) (getf g :invitee)) :test #'equal))
      (%refuse "~:[Name a game~;You have no game ~:*~a~]. ~:[You have no open games.~;Your open games: ~:*~{~a~^, ~}.~]" id open))
    g))

(defun %other (g member) (if (equal member (getf g :proposer)) (getf g :invitee) (getf g :proposer)))

(defun %colour-of (g member) (if (equal member (getf g :white)) "white" "black"))

(defun %set (kernel id &rest pairs)
  (loop for (col val) on pairs by #'cddr
        do (sql-exec (%db kernel) (format nil "UPDATE chess_games SET ~a=?1, updated_at=?2 WHERE game_id=?3" col)
                     val (iso8601 (now)) id)))

(defun %act (kernel id act by &optional detail)
  (append! kernel "chess.act" (let ((o (obj "game_id" id "act" act "by" by))) (when detail (setf (gethash "detail" o) detail)) o)))

(defun %tell (kernel g to text tag &optional where next)
  "One line to TO about game G, only when the game's players agreed arrivals reach them."
  (when (equal (getf g :arrivals) "perceive")
    (%push kernel to text tag (getf g :id) where next)))

(defun %reply (text &rest more) (let ((o (obj "text" text))) (loop for (k v) on more by #'cddr do (setf (gethash k o) v)) o))

(defun %describe (kernel g member)
  (format nil "Game ~a: ~a with ~a (you play ~a; ~a~@[; adjourning allowed~])"
          (getf g :id) (getf g :status) (%name kernel (%other g member))
          (cond ((getf g :white) (%colour-of g member))
                ((equal member (getf g :proposer)) (or (getf g :colour) "random"))
                (t (let ((c (getf g :colour))) (cond ((equal c "white") "black") ((equal c "black") "white") (t "random")))))
          (if (equal (getf g :arrivals) "perceive") "moves arrive" "moves wait until you look")
          (getf g :adjourning)))

;;; Acts

(defun %games (kernel member)
  (let ((rows (sql-rows (%db kernel) (format nil "SELECT ~a FROM chess_games WHERE (proposer=?1 OR invitee=?1) AND status IN ('proposed','playing','adjourned') ORDER BY created_at" +cols+) member)))
    (%reply (if rows
                (format nil "~{~a~^~%~}" (mapcar (lambda (r) (%describe kernel (%row->game r) member)) rows))
                (%no-live-games kernel member)))))

;;; An empty list read as loss (all three, 12-14: "the chess tool dropped all
;;; games" a minute after both games ended). Finished games leave the list by
;;; design, so the empty answer says so and names the last one.
(defun %no-live-games (kernel member)
  (let ((last (sql-row (%db kernel) (format nil "SELECT ~a FROM chess_games WHERE (proposer=?1 OR invitee=?1) AND status='finished' ORDER BY updated_at DESC LIMIT 1" +cols+) member)))
    (if last
        (let ((g (%row->game last)))
          (format nil "You have no games in play and no proposals. Finished games leave this list; your last, ~a with ~a, finished ~a (~a), and look with its id still reads it."
                  (getf g :id) (%name kernel (%other g member)) (getf g :result) (getf g :termination)))
        "You have no games or proposals.")))

(defun %propose (kernel member args)
  (let* ((invitee (%member-named kernel (obj-get args "opponent")))
         (colour (let ((c (obj-get args "colour"))) (if (member c '("white" "black") :test #'equal) c "random")))
         (arrivals (if (equal (obj-get args "arrivals") "perceive") "perceive" "look"))
         (adjourning (if (eq (obj-get args "adjourning") :false) 0 1)))
    (when (equal invitee member) (%refuse "You cannot play yourself here."))
    (let ((id (format nil "~(~36r~)" (+ (* (get-universal-time) 1000) (random 1000)))))
      (sql-exec (%db kernel) (format nil "INSERT INTO chess_games(~a) VALUES(?1,?2,?3,NULL,NULL,?4,?5,?6,'proposed','',NULL,NULL,NULL,?7,?7)" +cols+)
                id member invitee colour arrivals adjourning (iso8601 (now)))
      (%act kernel id "proposed" member (format nil "to ~a, proposer ~a, arrivals ~a, adjourning ~a" invitee colour arrivals adjourning))
      ;; The proposal always reaches the one asked: otherwise she could never know.
      (%push kernel invitee
                                    (format nil "~a proposes a game of chess: ~a plays ~a, no clocks, ~a~a. Game ~a; accept or decline."
                                            (%name kernel member) (%name kernel member) colour
                                            (if (equal arrivals "perceive") "moves arrive as they are made" "moves wait until you look")
                                            (if (= adjourning 1) ", adjourning allowed" "") id)
                                    "proposal" id)
      (%reply (format nil "Proposed to ~a as game ~a." (%name kernel invitee) id) "game_id" id
              "joined" (%joined id invitee (format nil "proposed to ~a, awaiting the answer" (%name kernel invitee))
                                (%name kernel invitee) kernel)))))

(defun %joined (id other where next kernel)
  "What the caller joined, for her list (the substrate's hold-joined): the game
by link, read through the board from then on."
  (obj "what" (format nil "a game of chess with ~a" (%name kernel other))
       "part" "play it through to the end"
       "link" (format nil "game ~a" id) "where" where "next" (or next :null)))

(defun %answer (kernel member args accept)
  (let ((g (%my-game kernel member (obj-get args "game_id"))))
    (unless (and (equal (getf g :status) "proposed") (equal member (getf g :invitee)))
      (%refuse "There is no proposal to you in game ~a." (getf g :id)))
    (if (not accept)
        (progn (%set kernel (getf g :id) "status" "declined") (%act kernel (getf g :id) "declined" member)
               ;; The answer always reaches the proposer, as the proposal always reaches
               ;; the one asked: "wait until you look" is about moves.
               (%push kernel (getf g :proposer) (format nil "~a declined game ~a." (%name kernel member) (getf g :id)) "answer" (getf g :id))
               (%reply "Declined."))
        (let* ((pc (getf g :colour))
               (pc (if (equal pc "random") (if (zerop (random 2)) "white" "black") pc))
               (white (if (equal pc "white") (getf g :proposer) member))
               (black (if (equal pc "white") member (getf g :proposer))))
          (%set kernel (getf g :id) "status" "playing" "white" white "black" black)
          (%act kernel (getf g :id) "accepted" member (format nil "white ~a, black ~a" white black))
          (let ((g (%game kernel (getf g :id))))
            ;; Always, whatever the arrivals (Angel, 12-14: she proposed a game that
            ;; waits for a look, was never told it was accepted with her to move,
            ;; and her list still said it was Aria's turn).
            (%push kernel (getf g :proposer)
                   (format nil "~a accepted game ~a. You play ~a~a." (%name kernel member) (getf g :id)
                           (%colour-of g (getf g :proposer)) (if (equal white (getf g :proposer)) "; your move" ""))
                   "answer" (getf g :id) "accepted, the game is on"
                   (if (equal white (getf g :proposer)) "me" (%name kernel white)))
            (%reply (format nil "Accepted. You play ~a~a." (%colour-of g member)
                            (if (equal white member) "; your move" (format nil "; ~a moves first" (%name kernel white))))
                    "joined" (%joined (getf g :id) (getf g :proposer) "accepted, the game is on"
                                      (if (equal white member) "me" (%name kernel white)) kernel)))))))

(defun %withdraw (kernel member args)
  "The proposer takes back a proposal not yet answered."
  (let ((g (%my-game kernel member (obj-get args "game_id"))))
    (unless (and (equal (getf g :status) "proposed") (equal member (getf g :proposer)))
      (%refuse "Game ~a is not a proposal of yours awaiting an answer." (getf g :id)))
    (%set kernel (getf g :id) "status" "withdrawn")
    (%act kernel (getf g :id) "withdrawn" member)
    ;; The proposal always reached the one asked, so its withdrawal does too.
    (%push kernel (getf g :invitee) (format nil "~a withdrew the proposal of game ~a." (%name kernel member) (getf g :id)) "answer" (getf g :id))
    (%reply "Withdrawn.")))

(defun %look (kernel member args)
  (let* ((g (%my-game kernel member (obj-get args "game_id")))
         (p (%rules "look" (getf g :moves)))
         (hist (obj-get p "history")))
    (%act kernel (getf g :id) "looked" member)
    (sql-exec (%db kernel) "INSERT INTO chess_looks(game_id,member,at) VALUES(?1,?2,?3) ON CONFLICT(game_id,member) DO UPDATE SET at=excluded.at"
              (getf g :id) member (iso8601 (now)))
    (%reply (format nil "Game ~a, ~a. You play ~a against ~a.~%~a~%~a~%Moves: ~a~@[~%~a offers a draw.~]~%~a"
                    (getf g :id) (getf g :status) (if (getf g :white) (%colour-of g member) "-")
                    (%name kernel (%other g member))
                    (obj-get p "board")
                    (cond ((member (getf g :status) '("finished") :test #'equal)
                           (format nil "Finished: ~a (~a)." (getf g :result) (getf g :termination)))
                          ((equal (getf g :status) "declined")
                           (format nil "Finished: declined by ~a." (%name kernel (getf g :invitee))))
                          ((equal (getf g :status) "withdrawn")
                           (format nil "Finished: withdrawn by ~a." (%name kernel (getf g :proposer))))
                          ((not (equal (getf g :status) "playing")) "")
                          (t (format nil "~a to move~:[~;, in check~]~a."
                                     (if (equal (obj-get p "turn") (%colour-of g member)) "You are" (format nil "~a is" (%name kernel (%other g member))))
                                     (eq t (obj-get p "check")) "")))
                    (if hist (format nil "~{~a~^ ~}" (loop for m in hist for i from 0
                                                           collect (if (evenp i) (format nil "~d.~a" (1+ (floor i 2)) m) m)))
                        "none yet")
                    (and (getf g :draw) (not (equal (getf g :draw) member)) (%name kernel (getf g :draw)))
                    (%seen-line kernel g member))
            "fen" (obj-get p "fen")
            "joined" (if (member (getf g :status) '("playing" "adjourned") :test #'equal)
                         (%joined (getf g :id) (%other g member) "in play" nil kernel)
                         :null))))

(defun %playing (kernel member args)
  (let ((g (%my-game kernel member (obj-get args "game_id"))))
    (unless (equal (getf g :status) "playing")
      (%refuse "Game ~a is ~a, not in play." (getf g :id) (getf g :status)))
    g))

(defun %finish (kernel g result termination by)
  (%set kernel (getf g :id) "status" "finished" "result" result "termination" termination "draw_offer_by" nil)
  (%act kernel (getf g :id) "finished" by (format nil "~a ~a" result termination)))

(defun %move (kernel member args)
  (let* ((g (%playing kernel member args))
         (text (string-trim " " (or (obj-get args "move") ""))))
    (unless (%plausible-move-p text) (%refuse "Give a move like Nf3, exd5, O-O or g1f3."))
    (let ((turn (obj-get (%rules "look" (getf g :moves)) "turn")))
      (unless (equal turn (%colour-of g member)) (%refuse "It is ~a's move." (%name kernel (%other g member)))))
    (let ((r (%rules "move" (getf g :moves) text)))
      (unless (eq t (obj-get r "ok")) (%refuse "~a" (or (obj-get r "reason") "That move is not legal here.")))
      (%set kernel (getf g :id) "moves" (obj-get r "moves") "draw_offer_by" nil)
      (%act kernel (getf g :id) "moved" member (obj-get r "uci"))
      (let* ((over (obj-get r "over"))
             (n (length (obj-get r "history")))
             (said (format nil "~d.~:[~;..~]~a" (ceiling n 2) (evenp n) (obj-get r "san"))))
        (when (hash-table-p over) (%finish kernel g (obj-get over "result") (obj-get over "termination") member))
        ;; A game whose moves wait for a look still says whose turn it is, with
        ;; no words and nothing of the move: the position is hers to read (Aria,
        ;; Angel, 12-14).
        (unless (or (hash-table-p over) (equal (getf g :arrivals) "perceive"))
          ;; Next only: where it stands, and when the other last looked, stay as
          ;; her row has them (Angel, 12-14).
          (%push kernel (%other g member) "" "turn" (getf g :id) nil "me"))
        (%tell kernel g (%other g member)
               (format nil "Game ~a: ~a played ~a~a" (getf g :id) (%name kernel member) said
                       (if (hash-table-p over)
                           (format nil ". The game is over: ~a (~a)." (obj-get over "result") (obj-get over "termination"))
                           (format nil ". Your move~:[~;; you are in check~]." (eq t (obj-get r "check")))))
               "move" (format nil "in play, after ~a" said) (unless (hash-table-p over) "me"))
        (apply #'%reply (format nil "Played ~a~a" said
                                (if (hash-table-p over)
                                    (format nil ". The game is over: ~a (~a)." (obj-get over "result") (obj-get over "termination"))
                                    "."))
               (unless (hash-table-p over)
                 (list "joined" (%joined (getf g :id) (%other g member) (format nil "you played ~a" said)
                                         (%name kernel (%other g member)) kernel))))))))

(defun %offer-draw (kernel member args)
  (let ((g (%playing kernel member args)))
    (when (getf g :draw) (%refuse "A draw is already offered in game ~a." (getf g :id)))
    (%set kernel (getf g :id) "draw_offer_by" member)
    (%act kernel (getf g :id) "offered-draw" member)
    (%tell kernel g (%other g member) (format nil "Game ~a: ~a offers a draw." (getf g :id) (%name kernel member)) "offer")
    (%reply "Draw offered. It stands until either of you moves.")))

(defun %answer-draw (kernel member args accept)
  (let ((g (%playing kernel member args)))
    (unless (and (getf g :draw) (not (equal (getf g :draw) member))) (%refuse "There is no draw offered to you in game ~a." (getf g :id)))
    (if accept
        (progn (%finish kernel g "1/2-1/2" "agreed draw" member)
               (%tell kernel g (%other g member) (format nil "Game ~a: ~a accepted the draw. The game is over." (getf g :id) (%name kernel member)) "answer")
               (%reply "Drawn by agreement."))
        (progn (%set kernel (getf g :id) "draw_offer_by" nil) (%act kernel (getf g :id) "declined-draw" member)
               (%tell kernel g (%other g member) (format nil "Game ~a: ~a declined the draw." (getf g :id) (%name kernel member)) "answer")
               (%reply "Draw declined; play on.")))))

(defun %resign (kernel member args)
  (let ((g (%my-game kernel member (obj-get args "game_id"))))
    (unless (member (getf g :status) '("playing" "adjourned") :test #'equal) (%refuse "Game ~a is not in play." (getf g :id)))
    (%finish kernel g (if (equal (%colour-of g member) "white") "0-1" "1-0") "resignation" member)
    (%tell kernel g (%other g member) (format nil "Game ~a: ~a resigned. The game is over." (getf g :id) (%name kernel member)) "answer")
    (%reply "Resigned. The game is over.")))

(defun %adjourn (kernel member args resume)
  (let ((g (%my-game kernel member (obj-get args "game_id"))))
    (unless (getf g :adjourning) (%refuse "Game ~a was agreed without adjourning." (getf g :id)))
    (if resume
        (progn (unless (equal (getf g :status) "adjourned") (%refuse "Game ~a is not adjourned." (getf g :id)))
               (%set kernel (getf g :id) "status" "playing") (%act kernel (getf g :id) "resumed" member)
               (%tell kernel g (%other g member) (format nil "Game ~a: ~a resumed it." (getf g :id) (%name kernel member)) "adjourn-request")
               (%reply "Resumed."))
        (progn (unless (equal (getf g :status) "playing") (%refuse "Game ~a is not in play." (getf g :id)))
               (%set kernel (getf g :id) "status" "adjourned") (%act kernel (getf g :id) "adjourned" member)
               (%tell kernel g (%other g member) (format nil "Game ~a: ~a adjourned it; the position is kept." (getf g :id) (%name kernel member)) "adjourn-request")
               (%reply "Adjourned; the position is kept.")))))

(defun %dispatch (kernel member method a args)
  (%ensure kernel)
  (progn
    (cond ((equal a "games") (%games kernel member))
          ((not (eq method :post)) (%refuse "Use POST."))
          ((equal a "propose") (%propose kernel member args))
          ((equal a "accept") (%answer kernel member args t))
          ((equal a "decline") (%answer kernel member args nil))
          ((equal a "look") (%look kernel member args))
          ((equal a "move") (%move kernel member args))
          ((equal a "offer_draw") (%offer-draw kernel member args))
          ((equal a "accept_draw") (%answer-draw kernel member args t))
          ((equal a "decline_draw") (%answer-draw kernel member args nil))
          ((equal a "resign") (%resign kernel member args))
          ((equal a "adjourn") (%adjourn kernel member args nil))
          ((equal a "resume") (%adjourn kernel member args t))
          ((equal a "withdraw") (%withdraw kernel member args))
          (t (%refuse "The board has no ~a." a)))))

(pai-v3.api::define-room-plugin-route "chess" (kernel member method subpath args)
  (%dispatch kernel member method subpath args))

;;; The operator's view of the games: derived from the game row and the rules
;;; on every request, nothing cached (Angel, 12-12: pin it, don't just say it).
(defun %games-view (kernel)
  (mapcar (lambda (r)
    (let* ((g (%row->game r)) (p (%rules "look" (getf g :moves))))
      (obj "game_id" (getf g :id) "status" (getf g :status)
           "white" (and (getf g :white) (%name kernel (getf g :white)))
           "black" (and (getf g :black) (%name kernel (getf g :black)))
           "proposer" (%name kernel (getf g :proposer)) "invitee" (%name kernel (getf g :invitee))
           "arrivals" (getf g :arrivals) "result" (or (getf g :result) :null)
           "mine" (if (member +operator+ (list (getf g :proposer) (getf g :invitee)) :test #'equal) t :false)
           "my_colour" (if (and (getf g :white) (member +operator+ (list (getf g :white) (getf g :black)) :test #'equal))
                           (%colour-of g +operator+) :null)
           "to_me" (if (equal (getf g :invitee) +operator+) t :false)
           "turn" (or (obj-get p "turn") :null) "check" (if (eq t (obj-get p "check")) t :false)
           "draw_offer_by" (if (getf g :draw) (%name kernel (getf g :draw)) :null)
           "adjourning" (if (getf g :adjourning) t :false)
           "looks" (let ((o (obj)))
                     (dolist (m (list (getf g :proposer) (getf g :invitee)) o)
                       (setf (gethash (%name kernel m) o) (or (%last-look kernel (getf g :id) m) :null))))
           ;; Each agent player's mind now, in words, as her body last told the room
           ;; (mind-now, observability.lisp): what kind of thing she is on, never
           ;; what she thinks (the operator, 2026-12-12).
           "minds" (let ((o (obj)))
                     (dolist (m (list (getf g :proposer) (getf g :invitee)) o)
                       (unless (equal m +operator+)
                         (let ((b (bt:with-lock-held (pai-v3.api::*room-member-bodies-lock*)
                                    (gethash m pai-v3.api::*room-member-bodies*))))
                           (setf (gethash (%name kernel m) o)
                                 (or (and (hash-table-p b) (obj-get b "mind")) :null))))))
           "termination" (or (getf g :termination) :null) "board" (obj-get p "board")
           "history" (or (obj-get p "history") '()) "updated" (getf g :updated)
           "pgn" (if (getf g :white)
                     (obj-get (%rules "pgn" (getf g :moves) (%name kernel (getf g :white)) (%name kernel (getf g :black))
                                      (or (getf g :result) "*") (subseq (getf g :created) 0 10)) "pgn")
                     :null))))
  (sql-rows (kernel-db kernel) (format nil "SELECT ~a FROM chess_games ORDER BY created_at DESC LIMIT 20" +cols+))))

;;; The operator's view: read only

(pai-v3.api:define-plugin-route "chess" (agent method subpath origin)
  (let ((kernel (pai-v3.api:agent-kernel agent)))
    (%ensure kernel)
    (cond
      ((equal subpath "act")
       (if (not (eq method :post))
           (pai-v3.api:plugin-reply "application/json" (json-encode (obj "error" "use POST")) :status 405)
           (let ((args (or (ignore-errors (json-parse (hunchentoot:raw-post-data :force-text t))) (obj))))
             (handler-case
                 (pai-v3.api:plugin-reply "application/json"
                                          (json-encode (%dispatch kernel +operator+ :post (or (obj-get args "action") "") args)))
               (pai-v3.api::room-error (e)
                 (pai-v3.api:plugin-reply "application/json" (json-encode (obj "error" (pai-v3.api::room-error-reason e))) :status 400))))))
      ((equal subpath "members.json")
       (pai-v3.api:plugin-reply "application/json"
                                (json-encode (obj "me" (%name kernel +operator+)
                                                  "members" (mapcar #'second (pai-v3.api::fleet-peers kernel))))))
      ((equal subpath "games.json")
       (pai-v3.api:plugin-reply "application/json" (json-encode (%games-view kernel))))
      (t (pai-v3.api:plugin-static (merge-pathnames "www/" *root*) subpath)))))

(pai-v3.api:plugin-menu-entry "chess" "Chess")
