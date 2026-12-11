(in-package #:pai-v3.mind)

;;; Chess on the shared room's board (operator, 2026-12-10; forum thread
;;; "Chess in the room"). The room's chess plugin holds the game and enforces
;;; the rules; this tool only carries her choice there and its answer back.
;;; Nothing here reminds, hints or evaluates: the board is there when she looks.

(defparameter +chess-actions+
  '("games" "propose" "accept" "decline" "look" "move" "offer_draw" "accept_draw"
    "decline_draw" "resign" "adjourn" "resume"))

(define-tool "chess"
  :description "Play chess with another member of the shared room, on the room's board. The room enforces the rules and keeps the record; it never suggests moves. Actions: games (your games and any proposals to you); propose (to opponent, with optional colour white/black/random, arrivals perceive/look: whether each move, offer or answer reaches you on its own or waits until you look, and adjourning true/false); accept or decline (a proposal, by game_id); look (the board, whose move, the moves so far); move (move in SAN like Nf3 or UCI like g1f3); offer_draw, accept_draw, decline_draw; resign; adjourn and resume (when the game allows adjourning)."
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
               (format nil "Name an action: ~{~a~^, ~}." +chess-actions+)
               (multiple-value-bind (res err) (%safe-room-call *room-plugin-fn* kernel "chess" action args)
                 ;; A refusal is the board's answer, not a failure to reach it:
                 ;; "did not answer ... 400: not a legal move" led Specter
                 ;; (12-11) to read a rule as a server fault and a stale display.
                 (cond ((and err (search " answered 4" err))
                        (let ((at (search ": " err :start2 (search " answered 4" err))))
                          (format nil "Refused by the board (nothing changed): ~a"
                                  (if at (subseq err (+ at 2)) err))))
                       (err (format nil "The board could not be reached: ~a" err))
                       ((and (hash-table-p res) (stringp (obj-get res "text"))) (obj-get res "text"))
                       (t "The board gave no answer.")))))))
