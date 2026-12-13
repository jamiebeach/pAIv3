(in-package #:pai-v3.mind)

;;; Chess on the shared room's board (operator, 2026-12-10; forum thread
;;; "Chess in the room"). The room's chess plugin holds the game and enforces
;;; the rules; this tool only carries her choice there and its answer back.
;;; Nothing here reminds, hints or evaluates: the board is there when she looks.

(defparameter +chess-actions+
  '("games" "propose" "accept" "decline" "look" "move" "offer_draw" "accept_draw"
    "decline_draw" "resign" "adjourn" "resume" "withdraw"))

(define-tool "chess"
  :description "Play chess with another member of the shared room, on the room's board. The room enforces the rules and keeps the record; it never suggests moves. Actions: games (your games and any proposals to you); propose (to opponent, with optional colour white/black/random, arrivals perceive/look: whether each move, offer or answer reaches you on its own or waits until you look, and adjourning true/false); accept or decline (a proposal, by game_id); withdraw (your own proposal, before it is answered); look (the board, whose move, the moves so far); move (move in SAN like Nf3 or UCI like g1f3); offer_draw, accept_draw, decline_draw; resign; adjourn and resume (when the game allows adjourning)."
  :summary "Play chess with another member on the shared room's board."
  :available :any
  :parameters (obj "type" "object"
                   "properties" (obj "action" (obj "type" "string" "enum" +chess-actions+)
                                     "game_id" (obj "type" "string" "description" "The game, as games or propose gave it.")
                                     "opponent" (obj "type" "string" "description" "Who to propose a game to, by name: another member, or the operator.")
                                     "colour" (obj "type" "string" "enum" (list "white" "black" "random"))
                                     "arrivals" (obj "type" "string" "enum" (list "perceive" "look"))
                                     "adjourning" (obj "type" "boolean")
                                     "move" (obj "type" "string" "description" "Your move, SAN (Nf3, O-O, e8=Q) or UCI (g1f3)."))
                   "required" (list "action"))
  :run (lambda (kernel thought-id args)
         (declare (ignore thought-id))
         (let ((action (obj-get args "action")))
           (if (not (member action +chess-actions+ :test #'equal))
               ;; Said plainly, so the call is not remembered as a read
               ;; (Aria's "status call", 12-11 10:41, returned only this).
               (format nil "There is no chess action ~s, so nothing was read or done. To see the board and the moves, use look. Actions: ~{~a~^, ~}."
                       (or action "") +chess-actions+)
               (multiple-value-bind (res err) (%safe-room-call *room-plugin-fn* kernel "chess" action args)
                 ;; A refusal is the board's answer, not a failure to reach it:
                 ;; "did not answer ... 400: not a legal move" led Specter
                 ;; (12-11) to read a rule as a server fault and a stale display.
                 (cond ((and err (search " answered 4" err))
                        (let ((at (search ": " err :start2 (search " answered 4" err))))
                          (format nil "Refused by the board (nothing changed): ~a"
                                  (if at (subseq err (+ at 2)) err))))
                       (err (format nil "The board could not be reached: ~a" err))
                       ((and (hash-table-p res) (stringp (obj-get res "text")))
                        (format nil "~a~@[~%~a~]" (obj-get res "text") (hold-joined kernel res)))
                       (t "The board gave no answer.")))))))

;;; A row of her list linked "game <id>" (open-threads.lisp) is read through
;;; the board when shown, so where it stands is the board's, not a summary's.
;;; Reading it is a look: it is her seeing the board.
(register-middle-link-reader
 "game"
 (lambda (kernel id)
   (multiple-value-bind (res err) (%safe-room-call *room-plugin-fn* kernel "chess" "look" (obj "game_id" id))
     (let ((text (and (null err) (hash-table-p res) (obj-get res "text"))))
       (when (stringp text)
         (let* ((lines (uiop:split-string text :separator '(#\Newline)))
                (turn (find-if (lambda (l) (or (search " to move" l) (search "Finished:" l))) lines))
                (moves (find-if (lambda (l) (eql 0 (search "Moves: " l))) lines))
                (toks (and moves (uiop:split-string (subseq moves 7) :separator '(#\Space))))
                (last-two (and toks (last toks (min 3 (length toks))))))
           (values (format nil "~@[last moves ~{~a~^ ~}; ~]~a" last-two (or turn ""))
                   (cond ((null turn) nil)
                         ((search "Finished:" turn) :finished)
                         ((eql 0 (search "You " turn)) :me)
                         (t :other))))))))
 :tool "chess")

;;; Her live games, for a list row whose summary could not see the id.
(register-middle-link-finder
 "game"
 (lambda (kernel)
   (multiple-value-bind (res err) (%safe-room-call *room-plugin-fn* kernel "chess" "games" (obj))
     (let ((text (and (null err) (hash-table-p res) (obj-get res "text"))))
       (when (stringp text)
         (loop for l in (uiop:split-string text :separator '(#\Newline))
               for colon = (search ": " l)
               when (and colon (eql 0 (search "Game " l)))
                 collect (cons (subseq l 5 colon) (format nil "chess ~a" (subseq l (+ colon 2))))))))))
