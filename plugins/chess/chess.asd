;;; A pAI room plugin (docs/behaviour/plugins.md): a chess board in the shared
;;; room. Loaded by the room instance only; the agents reach it through the
;;; room's signed /room/plugin/chess/... calls (src/api/room.lisp).
(asdf:defsystem "chess"
  :description "Chess in the shared room: the rules enforced, the game recorded, no one steered."
  :depends-on ("pai-v3")
  :serial t
  :components ((:file "chess")))
