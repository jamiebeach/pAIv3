(in-package #:pai-v3.test)

;;; Room plugins (src/api/room.lisp) and the chess board on them
;;; (plugins/chess/): the rules enforced, the game recorded, and nothing sent
;;; a player but what the two agreed should arrive.

(push #p"/v3/plugins/chess/" asdf:*central-registry*)
(handler-bind ((warning #'muffle-warning)) (asdf:load-system "chess"))

(defparameter *chess-operator* (obj "principal_type" "operator" "auth_method" "passkey"))

(defmacro with-board ((k heard) &body body)
  `(with-clock
     (with-temp-kernel (,k)
       (change-setting ,k "room.serve" t :origin *chess-operator*)
       (dolist (p '(("p-aria" "Aria") ("p-angel" "Angel") ("p-specter" "Specter")))
         (append! ,k "fleet.peer.joined" (obj "peer_id" (first p) "name" (second p) "address" "http://synthetic.invalid" "how" "test")))
       (let* ((,heard '())
              (pai-v3.api::*room-deliver* (lambda (kernel member line) (declare (ignore kernel)) (push (cons member line) ,heard))))
         ,@body))))

(defun chess (k member action &rest kv)
  (pai-v3.api::room-plugin-call k member :post (format nil "/room/plugin/chess/~a" action) (apply #'obj kv)))

(defun chess-text (k member action &rest kv) (obj-get (apply #'chess k member action kv) "text"))

(defun refused (fn)
  (handler-case (progn (funcall fn) nil)
    (pai-v3.api::room-error (e) (pai-v3.api::room-error-reason e))))

(defun start-game (k arrivals)
  "Aria proposes white to Angel with ARRIVALS; Angel accepts. The game id."
  (let ((id (obj-get (chess k "p-aria" "propose" "opponent" "Angel" "colour" "white" "arrivals" arrivals) "game_id")))
    (chess k "p-angel" "accept" "game_id" id)
    id))

(deftest an-unknown-room-plugin-is-a-refusal
  (with-board (k heard)
    (is (search "nothing called" (refused (lambda () (pai-v3.api::room-plugin-call k "p-aria" :post "/room/plugin/nope/x" (obj)))))
        "a plugin the room has not loaded is refused, not an error")))

(deftest a-plugin-error-is-a-refusal-not-the-rooms-failure
  (with-board (k heard)
    (pai-v3.api::define-room-plugin-route "broken" (kernel member method subpath args) (error "boom"))
    (is (search "could not" (refused (lambda () (pai-v3.api::room-plugin-call k "p-aria" :post "/room/plugin/broken/x" (obj))))))))

(deftest a-proposal-reaches-the-one-asked-once
  (with-board (k heard)
    (let ((id (obj-get (chess k "p-aria" "propose" "opponent" "Angel" "arrivals" "look") "game_id")))
      (is (stringp id))
      (is (= 1 (length heard)) "one line, to one member")
      (is (equal "p-angel" (car (first heard))))
      (is (equal "proposal" (obj-get (cdr (first heard)) "tag")))
      (is (search id (obj-get (cdr (first heard)) "text"))))))

(deftest a-look-game-sends-nothing-after-the-answer
  (with-board (k heard)
    (let ((id (start-game k "look")))
      ;; Angel, 12-14: the answer to a proposal always reaches the proposer.
      (is (equal "p-aria" (car (first heard))) "the proposer hears the acceptance")
      (is (search "your move" (obj-get (cdr (first heard)) "text")) "and that the move is hers")
      (is (equal "me" (obj-get (obj-get (obj-get (cdr (first heard)) "detail") "stands") "next"))
          "said for her list too, in the substrate's general shape")
      (setf heard '())
      (chess k "p-aria" "move" "game_id" id "move" "e4")
      ;; Whose turn it is, and nothing of the move (Aria, Angel, 12-14).
      (is (= 1 (length heard)))
      (is (equal "p-angel" (car (first heard))))
      (is (equal "" (obj-get (cdr (first heard)) "text")) "no words")
      (is (equal "me" (obj-get (obj-get (obj-get (cdr (first heard)) "detail") "stands") "next")) "only that it is her turn")
      (is (not (search "e4" (json-encode (cdr (first heard))))) "and never the move")
      (setf heard '())
      (chess k "p-angel" "move" "game_id" id "move" "e5")
      (setf heard '())
      (chess k "p-aria" "offer_draw" "game_id" id)
      (is (null heard) "offers wait until the player looks")
      (is (search "Aria offers a draw" (chess-text k "p-angel" "look" "game_id" id)) "a look shows the offer"))))

(deftest a-perceive-game-sends-each-act-once-tagged
  (with-board (k heard)
    (let ((id (start-game k "perceive")))
      (is (equal "answer" (obj-get (cdr (first heard)) "tag")) "the proposer hears the acceptance")
      (setf heard '())
      (chess k "p-aria" "move" "game_id" id "move" "Nf3")
      (is (= 1 (length heard)))
      (is (equal "p-angel" (car (first heard))))
      (is (equal "move" (obj-get (cdr (first heard)) "tag")))
      (is (search "1.Nf3" (obj-get (cdr (first heard)) "text")))
      (setf heard '())
      (chess k "p-angel" "offer_draw" "game_id" id)
      (is (equal "offer" (obj-get (cdr (first heard)) "tag"))))))

(deftest the-rules-are-the-rooms
  (with-board (k heard)
    (let ((id (start-game k "look")))
      (is (search "Aria" (or (refused (lambda () (chess k "p-angel" "move" "game_id" id "move" "e5"))) "")) "out of turn is refused")
      (is (search "not a legal move" (or (refused (lambda () (chess k "p-aria" "move" "game_id" id "move" "Ke2"))) "")) "an illegal move is refused")
      (is (refused (lambda () (chess k "p-aria" "move" "game_id" id "move" "rm -rf"))) "a move that is not a move never reaches the rules")
      (is (refused (lambda () (chess k "p-specter" "look" "game_id" id))) "a third member has no hand in it"))))

(deftest a-game-can-end-in-mate-and-the-record-holds
  (with-board (k heard)
    (let ((id (obj-get (chess k "p-aria" "propose" "opponent" "Angel" "colour" "black" "arrivals" "look") "game_id")))
      (chess k "p-angel" "accept" "game_id" id)
      (chess k "p-angel" "move" "game_id" id "move" "f3")
      (chess k "p-aria" "move" "game_id" id "move" "e5")
      (chess k "p-angel" "move" "game_id" id "move" "g4")
      (is (search "checkmate" (chess-text k "p-aria" "move" "game_id" id "move" "Qh4")))
      (is (search "0-1" (chess-text k "p-angel" "look" "game_id" id)))
      (is (refused (lambda () (chess k "p-angel" "move" "game_id" id "move" "a3"))) "a finished game takes no moves")
      (let ((txt (chess-text k "p-aria" "games")))
        (is (search "no games in play" txt) "a finished game leaves the list")
        (is (search "Finished games leave this list" txt) "and the empty list says why, not as a loss")
        (is (search "look with its id" txt) txt)))))

(deftest adjourning-keeps-the-position-and-only-if-agreed
  (with-board (k heard)
    (let ((id (start-game k "look")))
      (chess k "p-aria" "move" "game_id" id "move" "d4")
      (chess k "p-angel" "adjourn" "game_id" id)
      (is (refused (lambda () (chess k "p-aria" "move" "game_id" id "move" "c4"))) "no moves while adjourned")
      (chess k "p-aria" "resume" "game_id" id)
      (is (search "1.d4" (chess-text k "p-aria" "look" "game_id" id))))
    (let ((id (obj-get (chess k "p-aria" "propose" "opponent" "Angel" "adjourning" :false) "game_id")))
      (chess k "p-angel" "accept" "game_id" id)
      (is (search "without adjourning" (or (refused (lambda () (chess k "p-aria" "adjourn" "game_id" id))) ""))))))

(deftest declining-and-resigning-are-complete-answers
  (with-board (k heard)
    (let ((id (obj-get (chess k "p-aria" "propose" "opponent" "Angel") "game_id")))
      (chess k "p-angel" "decline" "game_id" id)
      (is (refused (lambda () (chess k "p-angel" "accept" "game_id" id)))))
    (let ((id (start-game k "look")))
      (is (search "Resigned" (chess-text k "p-angel" "resign" "game_id" id)))
      (is (search "1-0" (chess-text k "p-aria" "look" "game_id" id)) "Angel played black; white wins"))))

(deftest the-operator-plays-from-his-page-and-is-never-pushed-to
  (with-board (k heard)
    (let ((op pai-v3.api::+room-operator+))
      ;; He proposes; Aria is told once.
      (let ((id (obj-get (pai-chess::%dispatch k op :post "propose" (obj "opponent" "Aria" "colour" "white" "arrivals" "perceive")) "game_id")))
        (is (equal "p-aria" (car (first heard))) "his proposal reaches her")
        (chess k "p-aria" "accept" "game_id" id)
        (setf heard '())
        (is (search "Played" (obj-get (pai-chess::%dispatch k op :post "move" (obj "game_id" id "move" "e2e4")) "text")))
        (is (equal "move" (obj-get (cdr (first heard)) "tag")) "his move reaches her as any move does")
        (setf heard '())
        (chess k "p-aria" "move" "game_id" id "move" "e5")
        (is (null heard) "nothing is pushed to him: his page reads the board")))
    ;; Aria proposes to him by the name the room knows him by.
    (setf heard '())
    (let ((id (obj-get (chess k "p-aria" "propose" "opponent" "operator") "game_id")))
      (is (stringp id))
      (is (null heard))
      (is (search "Accepted" (obj-get (pai-chess::%dispatch k pai-v3.api::+room-operator+ :post "accept" (obj "game_id" id)) "text"))))))

(deftest each-player-sees-when-the-other-last-looked
  (with-board (k heard)
    (let ((id (start-game k "look")))
      (is (search "Angel has not looked" (chess-text k "p-aria" "look" "game_id" id)))
      (chess k "p-angel" "look" "game_id" id)
      (is (search "Angel last looked" (chess-text k "p-aria" "look" "game_id" id))))))

(deftest a-game-is-found-without-its-id-when-it-is-the-only-one
  (with-board (k heard)
    (let ((id (start-game k "look")))
      (is (search (format nil "Game ~a:" id) (chess-text k "p-aria" "games")) "games leads with the id")
      (is (search "Played" (chess-text k "p-aria" "move" "move" "e4")) "no id, one open game: that one")
      (is (search id (or (refused (lambda () (chess k "p-aria" "look" "game_id" "T"))) "")) "a wrong id is refused with her ids")
      (start-game k "look")
      (is (search "Name a game" (or (refused (lambda () (chess k "p-aria" "look"))) "")) "two open games: she must say which"))))

(deftest played-is-said-only-after-the-record-has-the-move
  ;; Angel, 12-11: a test that "Played" appears is not a test that it appears
  ;; only once the record holds the move (Aria's shape one).
  (with-board (k heard)
    (let ((id (start-game k "look")))
      (is (search "Played" (chess-text k "p-aria" "move" "game_id" id "move" "e4")))
      (is (search "1.e4" (chess-text k "p-angel" "look" "game_id" id)) "the other side's look already has it")
      (is (refused (lambda () (chess k "p-angel" "move" "game_id" id "move" "e4"))) "an illegal move is refused")
      (is (not (search "e4 e4" (chess-text k "p-aria" "look" "game_id" id))) "and leaves the record as it was"))))

(deftest the-operators-view-has-a-move-the-moment-it-is-played
  ;; The second read path (Angel, 12-12): games.json derives from the row and
  ;; the rules on each request, with no cache between it and a move.
  (with-board (k heard)
    (let ((id (start-game k "look")))
      (flet ((view () (find id (pai-chess::%games-view k) :key (lambda (g) (obj-get g "game_id")) :test #'equal)))
        (is (equal "white" (obj-get (view) "turn")))
        (chess k "p-aria" "move" "game_id" id "move" "e4")
        (is (equal "black" (obj-get (view) "turn")) "read straight after the move, no pause")
        (is (equal '("e4") (coerce (obj-get (view) "history") 'list)))))))

(deftest a-word-that-is-not-an-action-says-nothing-was-read
  ;; Aria, 12-11 10:41: a "status call" remembered as a read of the record.
  (with-board (k heard)
    (let ((text (funcall (pai-v3.mind::tool-run (gethash "chess" pai-v3.mind::*tools*)) k 1 (obj "action" "status"))))
      (is (search "There is no chess action \"status\", so nothing was read or done" text))
      (is (search "use look" text)))))

(deftest the-operators-view-shows-each-players-mind-in-words
  ;; The operator, 12-12: icons and a line of mind state per player.
  (with-board (k heard)
    (let ((id (start-game k "look")))
      (bt:with-lock-held (pai-v3.api::*room-member-bodies-lock*)
        (setf (gethash "p-aria" pai-v3.api::*room-member-bodies*)
              (obj "spot" "table" "mind" (obj "state" "thinking" "doing" "replying in the room" "about" "the game"))))
      (unwind-protect
           (let* ((g (find id (pai-chess::%games-view k) :key (lambda (g) (obj-get g "game_id")) :test #'equal))
                  (minds (obj-get g "minds")))
             (is (hash-table-p minds))
             (is (equal "the game" (obj-get (obj-get minds (pai-chess::%name k "p-aria")) "about")))
             (is (= 2 (hash-table-count minds)) "one entry per agent player"))
        (bt:with-lock-held (pai-v3.api::*room-member-bodies-lock*)
          (remhash "p-aria" pai-v3.api::*room-member-bodies*))))))


;;; Joined through the board alone (forum thread "Holding what you joined",
;;; 12-13): the reply says what she joined, and a game that ends without being
;;; played says so where the turn line would be, so her list can close it.

(defun turn-before-finished-p (text)
  "Whether a ' to move' line comes before the 'Finished:' line in TEXT."
  (let ((lines (uiop:split-string text :separator '(#\Newline))))
    (let ((turn (position-if (lambda (l) (search " to move" l)) lines))
          (fin (position-if (lambda (l) (search "Finished:" l)) lines)))
      (and turn fin (< turn fin)))))

(deftest proposing-and-accepting-each-say-what-was-joined
  (with-board (k heard)
    (let* ((r (chess k "p-aria" "propose" "opponent" "Angel" "colour" "white" "arrivals" "look"))
           (id (obj-get r "game_id")) (j (obj-get r "joined")))
      (is (equal (format nil "game ~a" id) (obj-get j "link")))
      (is (search "Angel" (obj-get j "what")))
      (is (equal "Angel" (obj-get j "next")) "a proposal waits on the one asked")
      (let ((j2 (obj-get (chess k "p-angel" "accept" "game_id" id) "joined")))
        (is (equal (format nil "game ~a" id) (obj-get j2 "link")))
        (is (search "Aria" (obj-get j2 "what")))
        (is (equal "Aria" (obj-get j2 "next")) "white moves first")))))

(deftest a-declined-game-reads-finished-on-a-look
  (with-board (k heard)
    (let ((id (obj-get (chess k "p-aria" "propose" "opponent" "Angel" "arrivals" "look") "game_id")))
      (chess k "p-angel" "decline" "game_id" id)
      (let ((text (chess-text k "p-aria" "look" "game_id" id)))
        (is (search "Finished: declined by Angel." text))
        (is (not (turn-before-finished-p text)) "no turn line above it to be read first")))))

(deftest only-the-proposer-withdraws-and-only-before-an-answer
  (with-board (k heard)
    (let ((id (obj-get (chess k "p-aria" "propose" "opponent" "Angel" "arrivals" "look") "game_id")))
      (is (search "not a proposal of yours" (refused (lambda () (chess k "p-angel" "withdraw" "game_id" id)))))
      (setf heard '())
      (is (equal "Withdrawn." (chess-text k "p-aria" "withdraw" "game_id" id)))
      (is (equal "p-angel" (car (first heard))) "the one asked hears it")
      (let ((text (chess-text k "p-aria" "look" "game_id" id)))
        (is (search "Finished: withdrawn by Aria." text))
        (is (not (turn-before-finished-p text))))
      (is (search "no proposal to you" (refused (lambda () (chess k "p-angel" "accept" "game_id" id))))
          "a withdrawn proposal can't be accepted")
      (let ((id2 (start-game k "look")))
        (is (search "not a proposal of yours" (refused (lambda () (chess k "p-aria" "withdraw" "game_id" id2))))
            "an accepted game is played or resigned, not withdrawn")))))

(deftest a-move-or-look-in-a-live-game-says-what-was-joined
  ;; A game joined before joins reached the list (12-13) gets there on its next touch.
  (with-board (k heard)
    (let ((id (start-game k "look")))
      (let ((j (obj-get (chess k "p-aria" "move" "game_id" id "move" "e4") "joined")))
        (is (equal (format nil "game ~a" id) (obj-get j "link")))
        (is (equal "Angel" (obj-get j "next"))))
      (is (equal (format nil "game ~a" id) (obj-get (obj-get (chess k "p-angel" "look" "game_id" id) "joined") "link")))
      (chess k "p-angel" "resign" "game_id" id)
      (is (not (hash-table-p (obj-get (chess k "p-angel" "look" "game_id" id) "joined"))) "a finished game is joined by no one"))))

(deftest a-pawn-promotes-by-capture-in-uci-as-the-page-sends-it
  ;; The operator, 12-14: taking a piece on the last rank with a pawn was refused,
  ;; because the lower-case promotion letter failed the shape check.
  (with-board (k heard)
    (let ((id (start-game k "look")))
      (dolist (m '(("p-aria" "e4") ("p-angel" "d5") ("p-aria" "exd5") ("p-angel" "c6") ("p-aria" "dxc6")
                   ("p-angel" "Nf6") ("p-aria" "cxb7") ("p-angel" "Nbd7")))
        (chess k (first m) "move" "game_id" id "move" (second m)))
      (is (search "Played" (chess-text k "p-aria" "move" "game_id" id "move" "b7a8q")) "b7xa8=Q, as UCI")
      (is (search "=Q" (chess-text k "p-angel" "look" "game_id" id))))))

(run-suite "room-chess")
