(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)
(use-package '#:pai-v3.recall)

;;; Interaction recall (design note interaction-recall): what the agent
;;; does or meets brings its impression to mind, once, when it matters.

(defun hop (k) (list (lineage-hop (kernel-agent-id k) "formed")))

(defun word-bag (text)
  (let ((v (make-list 768 :initial-element 0.0)))
    (loop with start = 0
          for end = (position-if-not #'alpha-char-p text :start start)
          for word = (string-downcase (subseq text start (or end (length text))))
          when (plusp (length word)) do (incf (nth (mod (sxhash word) 768) v) 1.0)
          while end do (setf start (1+ end)))
    v))

(defmacro with-recall ((k) &body body)
  `(with-temp-kernel (,k)
     (let ((*embedder* (lambda (texts) (mapcar #'word-bag texts)))
           (pai-v3.mind::*embedding-cache* '()))
       (setf *budget* (list :daily-microusd 100000000 :operator-reserve 0.2)
             pai-v3.mind::*embedder-resting-until* 0)
       (remhash ,k pai-v3.mind::*embedding-backfill-at*)
       ,@body)))

(defun context-text (k audience task)
  (format nil "~{~a~%~}" (mapcar (lambda (m) (obj-get m "content"))
                                 (assemble-context k (if (equal audience "operator") "operator-turn" "private-cognition")
                                                   (list :audience audience :task task)))))

(deftest writing-to-a-peer-brings-what-passed-between-you
  ;; The case that prompted the design: an agent wrote to its peer as a
  ;; stranger, hours after they had exchanged welcomes.
  (with-recall (k)
    (form-entity k :kind "person" :name "Nova" :lineage (hop k))
    (append! k "fleet.peer.joined" (obj "peer_id" "49463f05-c184" "name" "Nova" "address" "http://x" "how" "approved"))
    (append! k "fleet.board.posted"
             (obj "msg_id" "m-1" "thread_id" "t-1" "thread_title" "Hello" "author_id" "49463f05-c184"
                  "author_name" "Nova" "text" "Welcome to the fleet, peer." "operation_id" "op" "request_key" "rk"
                  "timestamp" 1))
    (let* ((thought (request-thought k "work" "share the portrait" :audience "operator"))
           (note (pai-v3.recall::recollection-note k thought "post_fleet_message"
                                                    "{\"peer_id\":\"49463f05-c184\",\"text\":\"Here is my portrait.\"}"
                                                    nil "Posted to Nova's board.")))
      (is (search "Recalled about Nova (person):" note) "acting toward a peer by its id brings it to mind")
      (is (search "Welcome to the fleet, peer." note) "with what passed between you, and when")
      (is (null (pai-v3.recall::recollection-note k thought "post_fleet_message" "{\"peer_id\":\"49463f05-c184\"}" nil "Posted."))
          "once per thought")
      (is (equal (list (first (first (find-entities k "Nova")))) (pai-v3.recall::recalled-in k thought))
          "and the recollection is recorded"))))

(deftest a-number-is-no-cue-and-a-step-note-is-capped
  ;; A value stored as an entity ("15") came to mind beside every result that
  ;; held a 15, and two impressions ran to 10,000 characters (2026-11-11).
  (with-recall (k)
    (form-entity k :kind "attribute_value" :name "15" :lineage (hop k))
    (let ((nova (form-entity k :kind "person" :name "Nova" :lineage (hop k))))
      (dotimes (i 40)
        (admit-fact k :subject nova :predicate "likes"
                      :object (form-entity k :kind "person" :name (format nil "Friend ~r" i) :lineage (hop k))
                      :text (format nil "Nova likes Friend ~r, ~a." i (make-string 900 :initial-element #\x))
                      :evidence (list (obj "kind" "original-utterance" "quote" "x")) :lineage (hop k))))
    (let ((thought (request-thought k "work" "read a page" :audience "operator")))
      (is (null (pai-v3.recall::recollection-note k thought "web_fetch" "{}" nil "Page: 15 items, 15 more."))
          "a bare number brings nothing to mind")
      (let ((note (pai-v3.recall::recollection-note k thought "web_fetch" "{}" nil "A page that mentions Nova.")))
        (is (search "Recalled about Nova" note))
        (is (<= (length note) (+ pai-v3.recall::*step-note-chars* 200)) "capped")
        (is (search "More is recalled about Nova" note))))))

(deftest a-thought-about-someone-starts-with-what-is-known
  (with-recall (k)
    (let ((sam (form-entity k :kind "person" :name "Sam" :lineage (hop k)))
          (lake (form-entity k :kind "place" :name "the lake" :lineage (hop k))))
      (admit-fact k :subject sam :predicate "likes" :object lake :text "Sam loves swimming in the lake."
                    :evidence (list (obj "kind" "original-utterance" "quote" "I love the lake")) :lineage (hop k))
      (let ((text (context-text k "operator" "How is Sam doing?")))
        (is (search "What comes to mind" text))
        (is (search "Recalled about Sam (person):" text))
        (is (search "Sam loves swimming in the lake." text) "what the graph knows"))
      (is (null (search "swimming" (context-text k "peer:someone" "How is Sam doing?")))
          "a peer's thought gets none of the operator's knowledge"))))

(deftest meaning-brings-up-what-no-name-did
  (with-recall (k)
    (change-setting k "recall.association_distance" 0.95d0 :origin (obj "principal_type" "operator") :reason "test")
    (let ((sam (form-entity k :kind "person" :name "Sam" :lineage (hop k)))
          (lee (form-entity k :kind "person" :name "Lee" :lineage (hop k))))
      (admit-fact k :subject lee :predicate "sibling_of" :object sam :text "Lee is Sam's peer, the one who paints."
                    :evidence (list (obj "kind" "original-utterance" "quote" "my peer Lee")) :lineage (hop k))
      (pai-v3.mind::request-missing-embeddings k :every 0)
      (loop repeat 200 until (eq :idle (run-scheduler-step k)))
      (let ((text (context-text k "operator" "Who paints in the family?")))
        (is (search "Recalled about Lee" text) "a fact near in meaning brings up who it is about")))))

(deftest multi-turn-semantic-cue-bridges-elliptical-turns
  ;; Bead v3-bo0: an elliptical follow-up turn inherits recent dialogue topic in its semantic cue.
  (with-recall (k)
    (form-memory k :kind "fact"
                   :content "SYNTHETIC operator paused mail and calendar reauthorization due to privacy concerns."
                   :sensitivity "operator-only")
    (pai-v3.mind::request-missing-embeddings k :every 0)
    (loop repeat 200 until (eq :idle (run-scheduler-step k)))
    (receive-turn k :channel "web" :audience "operator" :speaker "Operator"
                    :text "SYNTHETIC Thinking about mail and calendar privacy today."
                    :origin (obj "principal_type" "operator"))
    (let ((text (context-text k "operator" "What do you think about that?")))
      (is (search "paused mail and calendar reauthorization" text)
          "elliptical turn recalls memory via multi-turn semantic cue"))))

(deftest passive-lexical-fts-surfaces-unembedded-memory-and-older-experience
  ;; Bead v3-bo0: FTS5 surfaces keyword matches even when embeddings are unavailable,
  ;; with leading provenance and without echoing turns already in :dialogue.
  (with-temp-kernel (k)
    (let ((*embedder* (lambda (texts) (declare (ignore texts)) (error "embedder offline"))))
      (form-memory k :kind "fact"
                     :content "SYNTHETIC telescope mirror requires collimation before winter solstice."
                     :sensitivity "operator-only")
      (let ((text (context-text k "operator" "Any notes on telescope collimation?")))
        (is (search "telescope mirror requires collimation" text)
            "FTS5 surfaces matching memory even when embedder is offline")
        (is (search "a memory from today" text)
            "recalled memory leads with origin and age"))
      (is (null (search "winter solstice" (context-text k "peer:guest" "Any notes on telescope collimation?")))
          "peer audience never receives operator-only FTS5 memories"))))

(deftest temporal-semantic-channel-favors-same-day-relevant-memory
  ;; Bead v3-bo0: recent-memories-near boosts same-day semantically relevant memories
  ;; while excluding unrelated noise and respecting audience sensitivity.
  (with-recall (k)
    (let ((old-id (form-memory k :kind "fact"
                                 :content "SYNTHETIC evening bath routine with warm water and epsom salts."
                                 :sensitivity "operator-only"))
          (new-id (form-memory k :kind "fact"
                                 :content "SYNTHETIC evening bath running with warm water after training."
                                 :sensitivity "operator-only"))
          (noise-id (form-memory k :kind "fact"
                                   :content "SYNTHETIC quarterly tax spreadsheet reconciliation ledger."
                                   :sensitivity "operator-only")))
      (declare (ignore new-id noise-id))
      (pai-v3.mind::request-missing-embeddings k :every 0)
      (loop repeat 200 until (eq :idle (run-scheduler-step k)))
      ;; Age the older memory by 30 days.
      (sql-exec (kernel-db k) "UPDATE memory_nodes SET created_at=?1 WHERE id=?2"
                (iso8601 (- (now) (* 30 86400))) old-id)
      (let* ((vec (embed "evening bath warm water" k))
             (recent (recent-memories-near k vec "operator" :hours 48 :k 4 :max-distance 0.85d0)))
        (is (= 1 (length recent)) "only the relevant same-day memory enters temporal-semantic channel")
        (is (search "after training" (second (first recent))))
        (is (null (recent-memories-near k vec "peer:guest" :hours 48 :k 4 :max-distance 0.85d0))
            "audience sensitivity is enforced before scoring")))))

(run-suite "recall-mechanism")
