(in-package #:pai-v3.test)
(use-package (quote #:pai-v3.mind))

;;; Holding what you joined (docs/design/holding-what-you-joined.md, run 1):
;;; the scene summary names what she is in the middle of; each finished
;;; conversation records nothing open, already held, or offered once.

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

(deftest a-finished-conversation-records-what-she-is-in-the-middle-of
  (with-clock
    (with-temp-kernel (k)
      (%ot-room-scene k (format nil "Aria and I played some chess.~%OPEN:~%- my game of chess with Aria, my move"))
      (let ((sum (latest-scene-summary k "room:commons" "conversation")))
        (is sum)
        (is (not (search "OPEN" (format nil "~a" sum))) "the recap never carries the open list"))
      (is (equal "open" (sql-value (kernel-db k) "SELECT state FROM scene_open LIMIT 1")))
      (is (search "chess with Aria" (sql-value (kernel-db k) "SELECT lines FROM scene_open LIMIT 1"))))))

(deftest nothing-open-is-recorded-as-nothing-open
  (with-clock
    (with-temp-kernel (k)
      (%ot-room-scene k (format nil "Aria and I chatted.~%OPEN: none"))
      (is (equal "none" (sql-value (kernel-db k) "SELECT state FROM scene_open LIMIT 1"))))))

(deftest an-open-thread-is-offered-once-in-a-private-thought
  (with-clock
    (with-temp-kernel (k)
      (change-setting k "loop.enabled" t :origin *ot-operator* :reason "test")
      (change-setting k "quiet.enabled" t :origin *ot-operator* :reason "test")
      (setf (gethash (kernel-agent-id k) pai-v3.api::*loop-cursor*) 0)
      (%ot-room-scene k (format nil "Aria and I played some chess.~%OPEN:~%- my game of chess with Aria, my move"))
      (let ((before (or (sql-value (kernel-db k) "SELECT max(id) FROM thoughts") 0)))
        (pai-v3.api::loop-pass k)
        (let ((row (sql-row (kernel-db k) "SELECT id,origin,audience,reason FROM thoughts WHERE id>?1 AND reason LIKE '%look open%' LIMIT 1" before)))
          (is row "offered as a thought")
          (is (equal "introspection" (second row)))
          (is (equal "operator" (third row)) "private, not in the room")
          (is (search "Letting go is a complete answer" (fourth row)))
          (is (equal "offered" (sql-value (kernel-db k) "SELECT state FROM scene_open LIMIT 1")))
          (is (eql (first row) (sql-value (kernel-db k) "SELECT thought_id FROM scene_open LIMIT 1")) "the record names the thought")
          ;; Never again for the same conversation.
          (append! k "thought.ended" (obj "thought_id" (first row) "outcome" "concluded" "summary" "Let it go."))
          (pai-v3.mind:stream-reset k)
          (advance 120)
          (pai-v3.api::loop-pass k)
          (is (= 1 (sql-value (kernel-db k) "SELECT count(*) FROM thoughts WHERE reason LIKE '%look open%'"))))))))

(deftest a-thread-she-already-holds-is-settled-without-asking
  (with-clock
    (with-temp-kernel (k)
      (change-setting k "loop.enabled" t :origin *ot-operator* :reason "test")
      (change-setting k "quiet.enabled" t :origin *ot-operator* :reason "test")
      (setf (gethash (kernel-agent-id k) pai-v3.api::*loop-cursor*) 0)
      (append! k "carried.added" (obj "id" "c-1" "what" "Finish the chess match with Aria" "why" "test" "by" "agent"))
      (%ot-room-scene k (format nil "Aria and I played some chess.~%OPEN:~%- my chess match with Aria"))
      (pai-v3.api::loop-pass k)
      (is (zerop (sql-value (kernel-db k) "SELECT count(*) FROM thoughts WHERE reason LIKE '%look open%'")) "no thought")
      (is (equal "already-held" (sql-value (kernel-db k) "SELECT state FROM scene_open LIMIT 1"))))))

(deftest held-matching-needs-real-overlap
  (is (pai-v3.mind::already-held-p "my chess match with Aria" '("Finish the chess match with Aria")))
  (is (not (pai-v3.mind::already-held-p "my chess match with Aria" '("Ask Aria about her garden")))
      "sharing a name is not holding the thing"))

(run-suite "mind-open-threads")
