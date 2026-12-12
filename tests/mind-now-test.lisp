(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; The mind now, in words (the operator, 2026-12-12: watching the game and the
;;; room, one can't tell what each agent's mind is doing).

(deftest a-free-mind-says-so
  (with-temp-kernel (k)
    (let ((m (pai-v3.mind::mind-now k)))
      (is (equal "free" (obj-get m "state")))
      (is (eq :null (obj-get m "doing")))
      (is (eql 0 (obj-get m "paused"))))))

(deftest a-room-reply-is-a-room-reply-not-the-operators-turn
  (with-temp-kernel (k)
    (request-thought k "responding" "Aria spoke in the shared room, and it may be for you." :audience "room:commons")
    (let ((m (pai-v3.mind::mind-now k)))
      (is (equal "about to think" (obj-get m "state")) "queued, not yet running")
      (is (equal "replying in the room" (obj-get m "doing"))))
    (let ((live (pai-v3.mind::observed-live k)))
      (is (not (eq t (obj-get (obj-get (obj-get live "attention") "public_turn") "active")))
          "the page no longer calls it answering the operator")
      (is (equal "replying in the room" (obj-get (obj-get live "mind") "doing"))))))

(deftest the-operators-turn-is-still-the-operators
  (with-temp-kernel (k)
    (request-thought k "responding" "The operator wrote." :audience "operator")
    (is (equal "replying to the operator" (obj-get (pai-v3.mind::mind-now k) "doing")))
    (is (eq t (obj-get (obj-get (obj-get (pai-v3.mind::observed-live k) "attention") "public_turn") "active")))))

(deftest it-says-what-kind-of-thing-never-the-thought
  (with-temp-kernel (k)
    (request-thought k "unbidden" "I keep thinking about Nxe5 and whether it loses the knight." :audience "operator")
    (let ((text (json-encode (pai-v3.mind::mind-now k))))
      (is (search "wandering" text))
      (is (not (search "Nxe5" text)) "the thought's own words stay out"))))

(deftest background-memory-work-shows
  (with-temp-kernel (k)
    (request-work k "memory.seal" "room:commons" (obj) :priority :maintenance)
    (is (equal '("forming memories") (obj-get (pai-v3.mind::mind-now k) "background")))))

(run-suite "mind-now")
