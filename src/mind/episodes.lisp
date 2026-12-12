(in-package #:pai-v3.mind)

;;; Memories from conversation (bead v3-clp.24). v2 sealed conversation
;;; episodes: a stretch of talk with the operator, closed by two quiet hours
;;; or by its size, written up once by a model as a faithful summary with
;;; its subjects, retrieval cues and unresolved threads. Here each sealed
;;; episode becomes an episode memory, so recall and rumination have
;;; material without the agent remembering to remember. The write-up is
;;; checked before it is kept; an episode is sealed once, and how far the
;;; conversation is covered is recorded in the ledger.
;;;
;;; Exchanges with each fleet peer are sealed the same way (design note
;;; interaction-recall §7), one audience at a time: the operator's from the
;;; conversation, a peer's from the interactions the experience index keeps.
;;; A peer episode is the agent's own memory, kept operator-only, so one
;;; peer never recalls what passed with another.
;;;
;;; Every other conversation is sealed the same way: whatever audience the
;;; experience index has talk for (the shared room today, any place talk is
;;; received tomorrow), not a list of the ones someone thought of. The room's
;;; talk went unsealed until 2026-12-12 because only the operator and peers
;;; were listed, so a whole chess game left no memory (bead v3-8qx).

(define-setting "memory.episodes"
  :type :boolean :default :false :group "Memory"
  :description "Seal finished stretches of conversation (with the operator, with each fleet peer, in the shared room, wherever talk is received) into episode memories.")
(define-setting "memory.episode_quiet_seconds"
  :type :integer :min 60 :max 604800 :default 7200 :group "Memory"
  :description "How long the conversation must be quiet before its episode is sealed.")
(define-setting "memory.episode_max_turns"
  :type :integer :min 2 :max 200 :default 24 :group "Memory"
  :description "Most turns and replies in one episode; a longer stretch is cut into several.")
(define-setting "memory.episode_max_characters"
  :type :integer :min 1000 :max 200000 :default 36000 :group "Memory"
  :description "Most characters of conversation in one episode.")
(define-setting "memory.episodes_daily_usd"
  :type :number :min 0 :max 100 :default 0.5d0 :group "Memory"
  :description "Most episode sealing may spend in a UTC day.")

(define-event-type "memory.episode.sealed"
  :schema (("first_event_id" :integer) ("last_event_id" :integer) ("turns" :integer)
           ;; Empty lists are left out of an event, so these may be absent.
           ("memory_id" :string) ("subjects" :array :optional) ("retrieval_cues" :array :optional)
           ("unresolved_threads" :array :optional) ("model" :string) ("audience" :string :optional)))

(define-projection "memory_episodes"
  :kind :inline
  :consumes ("memory.episode.sealed")
  :tables ("CREATE TABLE IF NOT EXISTS memory_episodes (event_id INTEGER PRIMARY KEY, audience TEXT NOT NULL, first_event_id INTEGER NOT NULL, last_event_id INTEGER NOT NULL, turns INTEGER NOT NULL, memory_id TEXT NOT NULL, at TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS memory_episodes_last_idx ON memory_episodes(audience,last_event_id)")
  :reduce (lambda (db e)
            (let ((p (event-payload e)))
              (sql-exec db "INSERT INTO memory_episodes(event_id,audience,first_event_id,last_event_id,turns,memory_id,at) VALUES(?1,?2,?3,?4,?5,?6,?7)"
                        (event-id e) (or (obj-get p "audience") "operator") (obj-get p "first_event_id") (obj-get p "last_event_id")
                        (obj-get p "turns") (obj-get p "memory_id") (event-at e)))))

(defun episodes-sealed-through (kernel &optional (audience "operator"))
  (or (sql-value (kernel-db kernel) "SELECT last_event_id FROM memory_episodes WHERE audience=?1 ORDER BY last_event_id DESC LIMIT 1" audience) 0))

;;; Finding the next episode

(defun split-episode (rows now &key quiet max-turns max-characters)
  "The first episode in ROWS (event-id kind speaker rendered at, oldest
first) when it is finished, else nil. An episode ends at a quiet gap or at
its size; it is finished when something follows it, or when the
conversation has been quiet since."
  (let ((taken '()) (used 0) (previous nil))
    (dolist (row rows)
      (let ((at (parse-iso8601 (fifth row))))
        (when (and taken
                   (or (>= (- at previous) quiet)
                       (>= (length taken) max-turns)
                       (> (+ used (length (fourth row))) max-characters)))
          (return-from split-episode (nreverse taken)))
        (push row taken)
        (incf used (length (fourth row)))
        (setf previous at)))
    (when (and taken (>= (- now previous) quiet))
      (nreverse taken))))

(defun next-episode (kernel &optional (audience "operator"))
  (split-episode (if (equal audience "operator")
                     ;; Stamps in the operator's time: an episode written from UTC stamps
                     ;; recalled a 10:38 pm message as "around 03:38" (operator, 2026-11-07).
                     (mapcar (lambda (r) (list (first r) (second r) (third r) (localize-dialogue kernel (fourth r)) (fifth r)))
                             (sql-rows (kernel-db kernel)
                                       "SELECT event_id,kind,speaker,rendered,at FROM working_dialogue WHERE audience=?1 AND event_id>?2 AND kind IN (?3,?4) ORDER BY event_id LIMIT 400"
                                       "operator" (episodes-sealed-through kernel) "turn" "reply"))
                     (experience-items-after kernel audience (episodes-sealed-through kernel audience)))
                 (now)
                 :quiet (setting kernel "memory.episode_quiet_seconds")
                 :max-turns (setting kernel "memory.episode_max_turns")
                 :max-characters (setting kernel "memory.episode_max_characters")))

;;; Writing it up

(defparameter +episode-tool+
  (obj "type" "function"
       "function"
       (obj "name" "write_episode"
            "description" "Record this conversation episode as a memory."
            "parameters"
            (obj "type" "object"
                 "properties"
                 (obj "synopsis" (obj "type" "string" "description" "What happened, in a short paragraph, in the first person as me.")
                      "subjects" (obj "type" "array" "items" (obj "type" "string"))
                      "retrieval_cues" (obj "type" "array" "items" (obj "type" "string")
                                            "description" "Words or phrases someone might use when this episode should come back to mind.")
                      "unresolved_threads" (obj "type" "array" "items" (obj "type" "string")
                                                "description" "Questions or promises left open at the end."))
                 "required" (list "synopsis" "subjects" "retrieval_cues" "unresolved_threads")))))

(defun conversation-audiences (kernel)
  "Every audience other than the operator that the experience index holds
talk for (peer:<id>, room:<name>, ...)."
  (mapcar (lambda (r) (subseq (first r) 2))
          (sql-rows (kernel-db kernel) "SELECT scope FROM experience_scopes WHERE substr(scope,1,2)='a:' AND scope<>'a:operator' ORDER BY scope LIMIT 200")))

(defun %audience-kind (audience)
  (let ((colon (position #\: audience))) (if colon (subseq audience 0 colon) audience)))

(defun %episode-setting (audience)
  "What kind of conversation AUDIENCE's was, for the write-up's instruction."
  (let ((kind (%audience-kind audience)))
    (cond ((equal audience "operator") "a conversation you had with the operator")
          ((equal kind "peer") "an exchange you had with a fellow agent of your fleet, on your boards")
          ((equal kind "room") "a conversation in a shared room, with whoever was there (the operator, fellow agents of your fleet); keep who said what, and anything done together there, such as a game and how it ended")
          (t (format nil "a conversation of yours (~a)" audience)))))

(defun %episode-label (audience)
  (let ((kind (%audience-kind audience)))
    (cond ((equal audience "operator") "Conversation")
          ((equal kind "peer") "Fleet exchange")
          ((equal kind "room") "Room conversation")
          (t "Conversation"))))

(defun episode-messages (kernel rows &optional (audience "operator"))
  (list (obj "role" "system"
             "content" (format nil "You are ~a, writing a memory of ~a. ~
Write a faithful, retrieval-oriented account of the episode below: keep the operator's concrete words, the people, ~
places and things named, decisions, events in their life, and what was left open. Do not add anything the episode ~
does not say. If it is about a story or other fiction, say so, so it is never remembered as real. ~
Call write_episode exactly once." (kernel-agent-id kernel) (%episode-setting audience)))
        (obj "role" "user"
             "content" (format nil "~{~a~^~%~}" (mapcar (lambda (r) (format nil "[S~d] ~a" (first r) (fourth r))) rows)))))

(defparameter *episode-synopsis-chars* 2400)

(defun %strings (value &optional (most 12))
  "VALUE's non-empty strings, trimmed and without repeats, at most MOST."
  (let ((out '()))
    (dolist (v (if (listp value) value '()))
      (when (stringp v)
        (let ((s (string-trim '(#\Space #\Tab #\Newline) v)))
          (when (and (plusp (length s)) (<= (length s) 200) (not (member s out :test #'string-equal)))
            (push s out)))))
    (let ((kept (nreverse out))) (subseq kept 0 (min most (length kept))))))

(defun admit-episode (proposal)
  "The checked write-up as (synopsis subjects cues threads), or nil and why."
  (let ((synopsis (obj-get proposal "synopsis")))
    (cond ((not (stringp synopsis)) (values nil "no synopsis"))
          ((< (length (string-trim " " synopsis)) 20) (values nil "the synopsis is too short to remember"))
          (t (list (let ((s (string-trim '(#\Space #\Newline) synopsis)))
                     (subseq s 0 (min (length s) *episode-synopsis-chars*)))
                   (%strings (obj-get proposal "subjects"))
                   (%strings (obj-get proposal "retrieval_cues") 16)
                   (%strings (obj-get proposal "unresolved_threads") 8))))))

(defun episode-memory-text (rows synopsis cues threads &optional (audience "operator"))
  (format nil "~a~@[~%Still open: ~{~a~^; ~}~]~@[~%Cues: ~{~a~^, ~}~]~%(~a of ~a, S~d to S~d.)"
          synopsis threads cues (%episode-label audience)
          (subseq (fifth (first rows)) 0 10) (first (first rows)) (first (car (last rows)))))

(defun seal-episode (kernel work)
  "Seal the oldest finished episode with the work's audience (its entity)
into a memory."
  (let* ((audience (or (getf work :entity) "operator"))
         (rows (next-episode kernel audience)))
    (when rows
      (let* ((profile (profile-for kernel "episodes"))
             (reply (complete kernel profile (episode-messages kernel rows audience)
                              :tools (list +episode-tool+) :work-id (getf work :id) :lane "episodes"))
             (call (find "write_episode" (obj-get reply "tool_calls")
                         :key (lambda (c) (obj-get (obj-get c "function") "name")) :test #'equal))
             (proposal (and call (ignore-errors (json-parse (obj-get (obj-get call "function") "arguments"))))))
        (multiple-value-bind (admitted why) (and proposal (admit-episode proposal))
          (unless admitted
            (error 'handler-failure :class :model
                                    :reason (or why "the episode was not written up with write_episode")))
          (destructuring-bind (synopsis subjects cues threads) admitted
            (let ((memory (form-memory kernel :kind "episode"
                                              :content (episode-memory-text rows synopsis cues threads audience)
                                              :topic (format nil "~{~a~^; ~}" (subseq subjects 0 (min 3 (length subjects))))
                                              :owner "self" :source-event-id (first (car (last rows))))))
              (append! kernel "memory.episode.sealed"
                       (obj "first_event_id" (first (first rows)) "last_event_id" (first (car (last rows)))
                            "turns" (length rows) "memory_id" memory "subjects" subjects
                            "retrieval_cues" cues "unresolved_threads" threads
                            "model" (provider-profile-model profile) "audience" audience))
              (obj "memory" memory "turns" (length rows)))))))))

(define-handler "memory.seal" :run #'seal-episode :paid t :estimate-microusd 10000)

(defun request-episode-sealing (kernel)
  "When an episode of any conversation is finished, seal it."
  (when (and (eq t (setting kernel "memory.episodes"))
             (< (spent-today kernel "episodes") (* 1000000 (setting kernel "memory.episodes_daily_usd"))))
    (dolist (audience (cons "operator" (conversation-audiences kernel)))
      (when (and (not (work-pending-p kernel "memory.seal" audience))
                 (next-episode kernel audience))
        (request-work kernel "memory.seal" audience (obj) :priority :maintenance)))))
