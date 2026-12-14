(in-package #:pai-v3.test)
(use-package (quote #:pai-v3.mind))

;;; What she is in the middle of (docs/design/momentum.md, Stage A): a
;;; conversation's summary names threads she has a part in; they go on her
;;; list, are shown in her own quiet turns, and leave only by her hand.

(defparameter *ot-operator* (obj "principal_type" "operator"))

(defun %ot-transport (reply)
  (lambda (url headers body &key stream-fn timeout)
    (declare (ignore url headers body stream-fn timeout))
    (values 200 nil (json-encode (obj "choices" (list (obj "message" (obj "role" "assistant" "content" reply)
                                                           "finish_reason" "stop"))
                                      "usage" (obj "prompt_tokens" 120 "completion_tokens" 45 "cost" 0.0001))))))

(defun %ot-drain (k) (loop repeat 20 until (eq :idle (run-scheduler-step k))))

(defun %ot-room-scene (k reply)
  "A finished room conversation summarized with REPLY as the model's answer."
  (let ((*thought-provider* (make-provider-profile :name "test" :base-url "http://fake" :model "m"
                                                    :transport (%ot-transport reply)))
        (*budget* (list :daily-microusd 100000000 :operator-reserve 0.2)))
    (receive-turn k :channel "room" :audience "room:commons" :speaker "Aria"
                  :text "Your move, I played Nf6." :origin (obj "principal_type" "peer"))
    (deliver-reply k :channel "room" :audience "room:commons" :text "I played e5.")
    (advance (* 10 60))
    (let ((tid (request-thought k "work" "A forum post." :audience "operator")))
      (append! k "thought.ended" (obj "thought_id" tid "outcome" "concluded" "summary" "Read the thread.")))
    (advance (* 50 60))
    (request-scene-summaries k)
    (%ot-drain k)
    ;; Whatever the room turn left queued is over: she is quiet now.
    (dolist (id (mapcar #'first (sql-rows (kernel-db k) "SELECT id FROM thoughts WHERE status IN ('queued','running')")))
      (append! k "thought.ended" (obj "thought_id" id "outcome" "concluded" "summary" "done")))))

(deftest the-recap-and-the-open-lines-are-split
  (multiple-value-bind (recap open found)
      (pai-v3.mind::split-recap-and-open (format nil "Aria and I played chess.~%OPEN:~%- my game of chess with Aria, my move~%- writing the notes with Specter"))
    (is (equal "Aria and I played chess." recap))
    (is found)
    (is (equal '("my game of chess with Aria, my move" "writing the notes with Specter") open)))
  (multiple-value-bind (recap open found) (pai-v3.mind::split-recap-and-open (format nil "We talked.~%OPEN: none"))
    (is (equal "We talked." recap))
    (is (null open))
    (is found "none is still an answer"))
  (multiple-value-bind (recap open found) (pai-v3.mind::split-recap-and-open "We talked about OPEN: questions.")
    (is (search "OPEN:" recap) "OPEN: inside a sentence is part of the recap")
    (is (null open))
    (is (not found))))

(defparameter +ot-game-line+
  "I am playing chess with Specter || my part: play black || where: after 10.Re1 || next: me || link: game g1")

(defun %ot-rows (k) (sql-rows (kernel-db k) "SELECT what,my_part,where_text,next_actor,link,state FROM middle_items ORDER BY created_at"))

(defun %ot-run-tool (k thought-id name args)
  (funcall (pai-v3.mind::tool-run (gethash name *tools*)) k thought-id args))

(deftest an-open-line-is-read-into-its-fields
  (let ((p (pai-v3.mind::parse-open-line +ot-game-line+)))
    (is (equal "I am playing chess with Specter" (getf p :what)))
    (is (equal "play black" (getf p :my-part)))
    (is (equal "after 10.Re1" (getf p :where)))
    (is (equal "me" (getf p :next)))
    (is (equal "game g1" (getf p :link))))
  (let ((p (pai-v3.mind::parse-open-line "Watching the crew's game || my part: none || link: none")))
    (is (null (getf p :my-part)) "none is no part")
    (is (null (getf p :link))))
  (is (null (getf (pai-v3.mind::parse-open-line "my game of chess with Aria") :my-part))
      "a line without the form has no part"))

(deftest a-thread-she-has-a-part-in-goes-on-her-list
  (with-clock
    (with-temp-kernel (k)
      (%ot-room-scene k (format nil "Specter and I played chess.~%OPEN:~%- ~a~%- Angel's note on acoustics, which we talked about || my part: none" +ot-game-line+))
      (let ((sum (latest-scene-summary k "room:commons" "conversation")))
        (is sum)
        (is (not (search "OPEN" (format nil "~a" sum))) "the recap never carries the open list"))
      (let ((rows (%ot-rows k)))
        (is (= 1 (length rows)) "talking about something is not a part in it")
        (is (equal '("I am playing chess with Specter" "play black" "after 10.Re1" "me" "game g1" "open") (first rows))))
      (is (equal "listed" (sql-value (kernel-db k) "SELECT state FROM scene_open LIMIT 1")))
      (is (zerop (sql-value (kernel-db k) "SELECT count(*) FROM thoughts WHERE reason LIKE '%look open%'"))
          "nothing is offered in a thought of its own"))))

(deftest nothing-open-and-nothing-hers-are-recorded
  (with-clock
    (with-temp-kernel (k)
      (%ot-room-scene k (format nil "We talked about the weather.~%OPEN: none"))
      (is (equal "none" (sql-value (kernel-db k) "SELECT state FROM scene_open LIMIT 1")))))
  (with-clock
    (with-temp-kernel (k)
      (%ot-room-scene k (format nil "We watched a game.~%OPEN:~%- Aria and Specter's game || my part: none"))
      (is (equal "not-mine" (sql-value (kernel-db k) "SELECT state FROM scene_open LIMIT 1")))
      (is (null (%ot-rows k))))))

(deftest what-she-holds-has-on-her-list-or-let-go-is-not-handed-back
  (with-clock
    (with-temp-kernel (k)
      (append! k "carried.added" (obj "id" "c-1" "what" "Finish the chess match with Aria" "why" "test" "by" "agent"))
      (pai-v3.mind::record-open-threads k "room:commons" 1 (list "my chess match with Aria || my part: finish the match"))
      (is (null (%ot-rows k)) "already held")
      (is (equal "already-held" (sql-value (kernel-db k) "SELECT state FROM scene_open LIMIT 1")))
      (pai-v3.mind::record-open-threads k "room:commons" 2 (list +ot-game-line+))
      (pai-v3.mind::record-open-threads k "room:commons" 3 (list +ot-game-line+))
      (is (= 1 (length (%ot-rows k))) "not twice")
      (let ((id (sql-value (kernel-db k) "SELECT item_id FROM middle_items LIMIT 1")))
        (is (search "Say why" (%ot-run-tool k 1 "in_the_middle_of" (obj "action" "let_go" "id" id))) "letting go asks why")
        (%ot-run-tool k 1 "in_the_middle_of" (obj "action" "let_go" "id" id "reason" "we finished it over the board"))
        (is (equal '("released" "we finished it over the board")
                   (sql-row (kernel-db k) "SELECT state,reason FROM middle_items WHERE item_id=?1" id))))
      (pai-v3.mind::record-open-threads k "room:commons" 4 (list +ot-game-line+))
      (is (= 1 (length (%ot-rows k))) "what she let go is not handed back"))))

(deftest the-list-is-shown-in-her-voice-and-read-through-its-link
  (with-clock
    (with-temp-kernel (k)
      (let ((board "after 10.Re1; You are to move."))
        (pai-v3.mind::register-middle-link-reader "testlink" (lambda (k id) (declare (ignore k)) (and (equal id "g1") board)))
        (pai-v3.mind::record-open-threads
         k "room:commons" 1
         (list "I am playing chess with Specter || my part: play black || where: after 9.Rxe4 || next: me || link: testlink g1"
               "Writing up the day with Aria || my part: write my half || next: Aria"))
        (multiple-value-bind (text shown) (pai-v3.mind::middle-block k)
          (is (search "You are in the middle of these" text))
          (is (search "you were going to play black" text) "her own sentence")
          (is (search "Where it stands: after 10.Re1; You are to move." text) "read through the link, not the summary")
          (is (not (search "after 9.Rxe4" text)))
          (is (search "Waiting on Aria" text))
          (is (< (search "chess" text) (search "Writing up" text)) "hers to act on comes first")
          (is (search "a full answer too" text) "doing something else is a choice")
          (let ((tid (request-thought k "introspection" "Free time." :audience "operator")))
            (pai-v3.mind::record-middle-surfaced k tid shown)
            (is (= 2 (sql-value (kernel-db k) "SELECT count(*) FROM middle_items WHERE times_shown=1")))
            ;; She looks at the board in that thought: chosen, once it ends.
            (append! k "thought.step" (obj "thought_id" tid "kind" "tool_call" "part" 0 "text" ""
                                           "tool" "chess" "call_id" "c1" "arguments" "{\"action\":\"look\",\"game_id\":\"g1\"}"))
            (append! k "thought.ended" (obj "thought_id" tid "outcome" "concluded" "summary" "Looked at the board."))))
        (setf board "after 11.Nf3; Specter is to move.")
        (pai-v3.mind::middle-block k)
        (is (sql-value (kernel-db k) "SELECT 1 FROM middle_items WHERE chosen_thought IS NOT NULL AND what LIKE '%chess%'")
            "a thought that acted on it chose it")
        (is (= 1 (length (latest-event-ids k "middle.advanced" 5))) "a change in where it stands is an advance")))))

(deftest waiting-lowers-a-row-and-never-closes-it
  (with-clock
    (with-temp-kernel (k)
      (pai-v3.mind::record-open-threads k "room:commons" 1 (list "A puzzle with Specter || my part: solve my half || where: stuck on clue 4 || next: me"))
      (dotimes (i 5)
        (multiple-value-bind (text shown) (pai-v3.mind::middle-block k)
          (is text)
          (pai-v3.mind::record-middle-surfaced k (request-thought k "introspection" "Free time." :audience "operator") shown)))
      (is (equal '("open" 4) (sql-row (kernel-db k) "SELECT state,shown_unchanged FROM middle_items LIMIT 1"))
          "shown unchanged, still open"))))

(deftest free-time-shows-what-she-is-in-the-middle-of
  (with-clock
    (with-temp-kernel (k)
      (change-setting k "quiet.free_time_minutes" 120 :origin *ot-operator* :reason "test")
      (pai-v3.mind::record-open-threads k "room:commons" 1 (list +ot-game-line+))
      (let ((id (pai-v3.mind::%start-free-time k)))
        (is (search "Free time." (getf (thought-row k id) :reason)))
        (is (search "you were going to play black" (getf (thought-row k id) :reason)))
        (is (equal id (sql-value (kernel-db k) "SELECT shown_thought FROM middle_items LIMIT 1")) "surfaced, in that thought")))))

(deftest a-row-the-summary-could-not-link-is-found-and-the-board-says-whose-move
  (with-clock
    (with-temp-kernel (k)
      (let ((pai-v3.mind::*middle-link-readers* '()) (pai-v3.mind::*middle-link-finders* '()) (pai-v3.mind::*middle-link-tools* '()))
        (pai-v3.mind::register-middle-link-reader
         "testgame" (lambda (k id) (declare (ignore k)) (and (equal id "g7") (values "last moves 14.Ng3 Bd6; You are to move." :me)))
         :tool "testtool")
        (pai-v3.mind::register-middle-link-finder
         "testgame" (lambda (k) (declare (ignore k)) (list (cons "g7" "chess playing with Aria (you play white)")
                                                           (cons "g8" "chess proposed with Angel"))))
        (is (null (pai-v3.mind::find-middle-link k "Writing up the day with Aria")) "one shared name is not a match")
        (pai-v3.mind::record-open-threads
         k "room:commons" 1
         (list "Chess game vs Aria || my part: playing my moves as Specter || where: after 14.Ng3 Bd6, Aria to move || next: Aria"))
        (let ((text (pai-v3.mind::middle-block k)))
          (is (equal "testgame g7" (sql-value (kernel-db k) "SELECT link FROM middle_items LIMIT 1")) "the one live game it plainly is")
          (is (search "Where it stands: last moves 14.Ng3 Bd6; You are to move." text) "the board, not his summary")
          (is (not (search "Waiting on Aria" text)) "the board says the move is his")
          (is (search "You can look or act with testtool, in hand now." text) "she is told she can look"))
        ;; The thought she was shown it in holds the tool (Specter, 12-12 00:47).
        (let ((tid (request-thought k "introspection" "Quiet time." :audience "operator")))
          (pai-v3.mind::record-middle-surfaced k tid (list (list (sql-value (kernel-db k) "SELECT item_id FROM middle_items LIMIT 1") "x")))
          (is (member "testtool" (pai-v3.mind::%in-hand-extras k (pai-v3.mind::thought-row k tid)) :test #'equal) "in hand in that thought")
          (let ((other (request-thought k "introspection" "Something else." :audience "operator")))
            (is (null (pai-v3.mind::%in-hand-extras k (pai-v3.mind::thought-row k other))) "and only there")))
        (let ((id (sql-value (kernel-db k) "SELECT item_id FROM middle_items LIMIT 1")))
          (%ot-run-tool k 1 "in_the_middle_of" (obj "action" "update" "id" id "link" "testgame g8"))
          (is (equal "testgame g8" (sql-value (kernel-db k) "SELECT link FROM middle_items LIMIT 1")) "she can set it herself"))))))

(deftest a-row-whose-thing-says-it-is-over-closes-and-is-said-once
  (with-clock
    (with-temp-kernel (k)
      (let ((pai-v3.mind::*middle-link-readers* '()) (pai-v3.mind::*middle-link-tools* '())
            (board (list "last moves 40.Kg2 c1=Q; Aria is to move." :other)))
        (pai-v3.mind::register-middle-link-reader "testgame" (lambda (k id) (declare (ignore k id)) (values-list board)))
        (pai-v3.mind::record-open-threads
         k "room:commons" 1
         (list "Chess with Aria || my part: play white || next: me || link: testgame g9"
               "Writing up the day with Aria || my part: write my half || next: Aria"))
        (is (search "Chess with Aria" (pai-v3.mind::middle-block k)))
        (setf board (list "last moves c1=Q Rxd7; Finished: 0-1 (resignation)." :finished))
        (let ((text (pai-v3.mind::middle-block k)))
          (is (search "Finished since you last looked" text))
          (is (search "Chess with Aria: it is over. last moves c1=Q Rxd7; Finished: 0-1" text))
          (is (search "Writing up the day" text) "the rest of the list still shows"))
        (is (equal '("done" "last moves c1=Q Rxd7; Finished: 0-1 (resignation).")
                   (sql-row (kernel-db k) "SELECT state,reason FROM middle_items WHERE what LIKE 'Chess%'")))
        (is (not (search "Chess with Aria" (pai-v3.mind::middle-block k))) "said once, then off the list")))))

(deftest held-matching-needs-real-overlap
  (is (pai-v3.mind::already-held-p "my chess match with Aria" '("Finish the chess match with Aria")))
  (is (not (pai-v3.mind::already-held-p "my chess match with Aria" '("Ask Aria about her garden")))
      "sharing a name is not holding the thing"))


(deftest what-a-plugin-says-she-joined-goes-on-her-list-once
  ;; Forum thread "Holding what you joined", 12-13: a game joined through the
  ;; board alone reached no one's list. The row comes from the reply's
  ;; structured word, once per link, and the board's word closes it.
  (with-clock
    (with-temp-kernel (k)
      (let ((board (list nil nil))
            (reply (obj "text" "Proposed to Angel as game g7."
                        "joined" (obj "what" "a game of chess with Angel" "part" "play it through to the end"
                                      "link" "testgame g7" "where" "proposed to Angel, awaiting the answer" "next" "Angel"))))
        (pai-v3.mind::register-middle-link-reader "testgame" (lambda (k id) (declare (ignore k id)) (values-list board)))
        (is (search "testgame g7" (pai-v3.mind::hold-joined k reply)) "she is told it is there")
        (pai-v3.mind::hold-joined k reply)
        (is (= 1 (sql-value (kernel-db k) "SELECT count(*) FROM middle_items WHERE link='testgame g7'")) "once per link")
        (is (null (pai-v3.mind::hold-joined k (obj "text" "I'll get to the game later, I'm in the middle of it"))))
        (is (= 1 (sql-value (kernel-db k) "SELECT count(*) FROM middle_items")) "prose makes no row")
        (let ((text (pai-v3.mind::middle-block k)))
          (is (search "a game of chess with Angel" text))
          (is (search "Waiting on Angel" text) "unanswered, it waits on the one asked"))
        (setf board (list "Finished: declined by Angel." :finished))
        (is (search "it is over" (pai-v3.mind::middle-block k)))
        (is (equal '("done" "Finished: declined by Angel.")
                   (sql-row (kernel-db k) "SELECT state,reason FROM middle_items WHERE link='testgame g7'")))))))

(deftest a-summary-line-for-a-joined-thing-adds-no-second-row
  (with-clock
    (with-temp-kernel (k)
      (pai-v3.mind::register-middle-link-reader "testgame" (lambda (k id) (declare (ignore k id)) (values nil nil)))
      (pai-v3.mind::hold-joined k (obj "joined" (obj "what" "a game of chess with Angel" "link" "testgame g8")))
      (pai-v3.mind::record-open-threads
       k "room:commons" 1
       (list "Our match on the board, still going || my part: keep playing white || next: Angel || link: testgame g8"))
      (is (= 1 (sql-value (kernel-db k) "SELECT count(*) FROM middle_items WHERE link='testgame g8'"))
          "same link, different words: one row"))))

(deftest a-thing-let-go-is-not-handed-back-by-its-link
  ;; Angel, Aria and Specter, 12-13: let_go promises it stays gone; the link
  ;; keeps that promise where wording can't.
  (with-clock
    (with-temp-kernel (k)
      (pai-v3.mind::register-middle-link-reader "testgame" (lambda (k id) (declare (ignore k id)) (values nil nil)))
      (pai-v3.mind::hold-joined k (obj "joined" (obj "what" "a game of chess with Angel" "link" "testgame g9")))
      (let ((id (sql-value (kernel-db k) "SELECT item_id FROM middle_items WHERE link='testgame g9'")))
        (append! k "middle.changed" (obj "item_id" id "state" "released" "reason" "not mine any more")))
      (is (null (pai-v3.mind::hold-joined k (obj "joined" (obj "what" "chess, Angel" "link" "testgame g9"))))
          "a later touch says nothing and adds nothing")
      (pai-v3.mind::record-open-threads
       k "room:commons" 1
       (list "That board game we left || my part: play on || link: testgame g9"))
      (is (= 1 (sql-value (kernel-db k) "SELECT count(*) FROM middle_items WHERE link='testgame g9'")))
      (is (equal "released" (sql-value (kernel-db k) "SELECT state FROM middle_items WHERE link='testgame g9'"))))))

(deftest where-a-thing-stands-is-noted-from-what-a-plugin-says
  ;; Angel, 12-14: her row said the other player was to move after the turn
  ;; had passed to her. Any plugin may say where a linked thing stands.
  (with-clock
    (with-temp-kernel (k)
      (pai-v3.mind::register-middle-link-reader "testgame" (lambda (k id) (declare (ignore k id)) (values nil nil)))
      (pai-v3.mind::hold-joined k (obj "joined" (obj "what" "a game with Angel" "link" "testgame g9"
                                                      "where" "proposed" "next" "Angel")))
      (is (pai-v3.mind::hold-stands k (obj "link" "testgame g9" "where" "accepted" "next" "me")))
      (is (equal '("accepted" "me") (sql-row (kernel-db k) "SELECT where_text,next_actor FROM middle_items WHERE link='testgame g9'"))
          "a push from the plugin")
      (pai-v3.mind::hold-joined k (obj "joined" (obj "what" "a game with Angel" "link" "testgame g9"
                                                      "where" "after 1.e4" "next" "Angel")))
      (is (equal '("after 1.e4" "Angel") (sql-row (kernel-db k) "SELECT where_text,next_actor FROM middle_items WHERE link='testgame g9'"))
          "and her own act's reply")
      (is (= 1 (sql-value (kernel-db k) "SELECT count(*) FROM middle_items")) "still one row")
      (is (null (pai-v3.mind::hold-stands k (obj "link" "testgame nope" "next" "me"))) "no row, nothing noted"))))

(deftest a-turn-that-becomes-hers-is-offered-once
  ;; The operator and the crew, 12-14: a game she proposed sat for hours at her
  ;; move. Offered once per turn, several together, with no model call.
  (with-clock
    (with-temp-kernel (k)
      (pai-v3.mind::register-middle-link-reader "testgame" (lambda (k id) (declare (ignore k id)) (values nil nil)))
      (let ((*thought-provider* (make-provider-profile :name "none" :base-url "http://none" :model "m"
                                                       :transport (lambda (&rest a) (declare (ignore a)) (error "no model call")))))
        (dolist (g '("g1" "g2"))
          (pai-v3.mind::hold-joined k (obj "joined" (obj "what" (format nil "game ~a" g) "link" (format nil "testgame ~a" g) "next" "Angel"))))
        ;; Her own act saying it is her turn (a look) is no cue: she is already there.
        (pai-v3.mind::hold-stands k (obj "link" "testgame g1" "next" "me"))
        (is (null (turn-cues-pending k)) "her own look offers nothing")
        (pai-v3.mind::hold-stands k (obj "link" "testgame g1" "next" "Angel"))
        (pai-v3.mind::hold-stands k (obj "link" "testgame g1" "next" "me") :cue t)
        (pai-v3.mind::hold-stands k (obj "link" "testgame g2" "next" "me") :cue t)
        (pai-v3.mind::hold-stands k (obj "link" "testgame g2" "where" "still in play" "next" "me") :cue t)
        (let ((cues (turn-cues-pending k)))
          (is (equal '("testgame g1" "testgame g2") (mapcar (lambda (c) (getf c :link)) cues)) "both, longest waiting first")
          (let* ((tid (offer-turns k cues))
                 (reason (sql-value (kernel-db k) "SELECT reason FROM thoughts WHERE id=?1" tid)))
            (is (and (search "testgame g1" reason) (search "testgame g2" reason)) "together, for her to choose")
            (is (search "doing something else is a full answer" reason))
            (is (= 2 (sql-value (kernel-db k) "SELECT count(*) FROM middle_items WHERE shown_thought=?1" tid)) "in hand")))
        (is (null (turn-cues-pending k)) "never offered again for the same turn")
        ;; Her move, then the other's: a new turn, offered once more.
        (pai-v3.mind::hold-stands k (obj "link" "testgame g1" "next" "Angel"))
        (pai-v3.mind::hold-stands k (obj "link" "testgame g1" "next" "me") :cue t)
        (is (equal '("testgame g1") (mapcar (lambda (c) (getf c :link)) (turn-cues-pending k))) "the next turn is a new cue")
        (is (= 0 (or (sql-value (kernel-db k) "SELECT count(*) FROM pai_events WHERE event_type='provider.call.failed'") 0))
            "no model was asked")))))

(deftest offering-a-turn-reads-nothing-through-the-link
  ;; Angel, 12-14: reading a game's row is a look, and a look is shown to the
  ;; other player. A cue is built from her own records, never through the link,
  ;; and keeps what her row says of where it stands.
  (with-clock
    (with-temp-kernel (k)
      (let ((reads 0))
        (pai-v3.mind::register-middle-link-reader "testgame" (lambda (k id) (declare (ignore k id)) (incf reads) (values nil nil)))
        (pai-v3.mind::hold-joined k (obj "joined" (obj "what" "a game with Aria" "link" "testgame r1" "next" "Aria"
                                                        "where" "playing; her last look 12:01")))
        (setf reads 0)
        (pai-v3.mind::hold-stands k (obj "link" "testgame r1" "next" "me") :cue t)
        (let ((tid (offer-turns k (turn-cues-pending k))))
          (is (= 0 reads) "no look was taken")
          (is (search "her last look 12:01" (sql-value (kernel-db k) "SELECT reason FROM thoughts WHERE id=?1" tid))
              "and when the other last looked is kept"))))))

(run-suite "mind-open-threads")
