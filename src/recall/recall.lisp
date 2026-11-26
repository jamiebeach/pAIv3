(in-package #:pai-v3.recall)

;;; Interaction recall (design note interaction-recall §2-§5): anything the
;;; agent perceives or does is a cue; what the cue names exactly, and what
;;; it resembles in meaning, bring their impressions to mind, once per
;;; thought, within a budget.
;;;
;;; Two hooks, both the mind's general extension points:
;;; - at a stimulus, the context slot :recollection: the task and the last
;;;   lines of conversation, by name and identifier; the task also by
;;;   meaning (graph facts and interactions), with the memories nearest it;
;;; - at each tool call, a step note: the call's arguments and result, by
;;;   name and identifier only (cheap; no embedding per step).
;;;
;;; Every recollection is an event, so what came to mind, and from what,
;;; can be seen and the thresholds tuned.

(define-setting "recall.anchors_per_cue"
  :type :integer :min 1 :max 8 :default 3 :group "Memory"
  :description "Most things one cue brings to mind (a thought's start; a tool call brings at most two).")
(define-setting "recall.association_distance"
  :type :number :min 0 :max 1 :default 0.3d0 :group "Memory"
  :description "How close in meaning a fact or interaction must be to a cue to bring what it names to mind (cosine distance; lower is stricter). Start strict and loosen on evidence.")

(define-event-type "recall.recollected"
  :schema (("thought_id" :integer :optional) ("hook" :string) ("anchors" :array) ("cue" :string)))

(define-projection "recollections"
  :kind :inline
  :version 2
  :consumes ("recall.recollected")
  :tables ("CREATE TABLE IF NOT EXISTS recollections (thought_id INTEGER NOT NULL, anchor TEXT NOT NULL, hook TEXT NOT NULL, at TEXT NOT NULL, PRIMARY KEY(thought_id,anchor))"
           ;; How often and how lately each anchor came to mind: what sleep revises.
           "CREATE TABLE IF NOT EXISTS recall_activity (anchor TEXT PRIMARY KEY, kind TEXT NOT NULL, times INTEGER NOT NULL, last_at TEXT NOT NULL)"
           "CREATE INDEX IF NOT EXISTS recall_activity_recent_idx ON recall_activity(kind,last_at)")
  :reduce (lambda (db e)
            (let* ((p (event-payload e)) (thought (obj-get p "thought_id")))
              (dolist (anchor (obj-get p "anchors"))
                (sql-exec db "INSERT INTO recall_activity(anchor,kind,times,last_at) VALUES(?1,'anchor',1,?2) ON CONFLICT(anchor) DO UPDATE SET times=times+1,last_at=excluded.last_at"
                          anchor (event-at e))
                (when (integerp thought)
                  (sql-exec db "INSERT OR IGNORE INTO recollections(thought_id,anchor,hook,at) VALUES(?1,?2,?3,?4)"
                            thought anchor (obj-get p "hook") (event-at e)))))))

(defun recently-recalled (kernel &key (days 7) (limit 20))
  "Anchors that came to mind in the last DAYS, most recent first."
  (mapcar #'first (sql-rows (kernel-db kernel)
                            "SELECT anchor FROM recall_activity WHERE kind=?1 AND last_at>=?2 ORDER BY last_at DESC LIMIT ?3"
                            "anchor" (iso8601 (- (now) (* days 86400))) limit)))

(defun recalled-in (kernel thought-id)
  "The anchors already brought to mind in THOUGHT-ID."
  (and (integerp thought-id)
       (mapcar #'first (sql-rows (kernel-db kernel) "SELECT anchor FROM recollections WHERE thought_id=?1 LIMIT 200" thought-id))))

(defun %record (kernel thought-id hook anchors cue)
  (append! kernel "recall.recollected"
           (obj "thought_id" thought-id "hook" hook "anchors" anchors
                "cue" (let ((c (substitute #\Space #\Newline cue))) (subseq c 0 (min 300 (length c)))))))

;;; From a cue to anchors

(defun %exact-anchors (kernel text)
  "Anchors TEXT names: graph entities by name or alias (those with most
facts first), and identifiers bound to a meaning, as the entity they name
or as an anchor of their own. Second value: the entity rows named."
  (let ((named (entities-named-in kernel text)))
    (values (remove-duplicates
             (append (mapcar #'first named)
                     (loop for (handle label) in (handles-in kernel text)
                           collect (let ((e (first (find-entities kernel label))))
                                     (if e (first e) (format nil "h:~a" handle)))))
             :test #'equal :from-end t)
            named)))

(defun %associated-anchors (kernel vector audience)
  "Anchors brought up by meaning: those named by the facts and interactions
nearest VECTOR, within the association distance."
  (let ((limit (setting kernel "recall.association_distance")))
    (remove-duplicates
     (append
      ;; Graph facts are the operator's knowledge.
      (when (equal audience "operator")
        (loop for (id d) in (facts-near kernel vector :pool 6)
              for row = (live-fact kernel id)
              when (and row (< d limit)) append (list (second row) (fourth row))))
      (loop for (nil d gist) in (experience-near kernel vector audience :pool 6)
            when (and gist (< d limit)) append (%exact-anchors kernel gist))
      ;; The written sense of someone, recalled by meaning.
      (when (equal audience "operator")
        (loop for (anchor d) in (impressions-near kernel vector)
              when (< d limit) collect anchor)))
     :test #'equal :from-end t)))

(defun %impressions (kernel anchors audience open-worlds)
  "(anchor text) for each of ANCHORS that has an impression."
  (loop for anchor in anchors
        for imp = (ignore-errors (impression kernel anchor audience :open-worlds open-worlds))
        when imp collect (list anchor (render-impression imp))))

;;; At a stimulus: what comes to mind as a thought starts

(define-slot-source :recollection (kernel request max)
  (let* ((audience (getf request :audience))
         (thought (getf request :thought-id))
         (task (or (getf request :query) (getf request :task) ""))
         (recent (format nil "~{~a~%~}" (mapcar #'dialogue-row-text
                                                (recent-dialogue kernel audience :token-budget 600 :max-rows 4))))
         (vector (ignore-errors (embed task kernel)))
         (already (recalled-in kernel thought))
         (most (setting kernel "recall.anchors_per_cue")))
    (multiple-value-bind (exact named) (%exact-anchors kernel (format nil "~a~%~a" task recent))
      (let* ((anchors (remove-if (lambda (a) (member a already :test #'equal))
                                 (remove-duplicates (append exact (and vector (%associated-anchors kernel vector audience)))
                                                    :test #'equal :from-end t)))
             (shown (%impressions kernel (subseq anchors 0 (min most (length anchors))) audience
                                  (open-worlds-for kernel named)))
             (texts (mapcar #'second shown))
             (memories (and vector
                            (remove-if (lambda (row) (some (lambda (text) (search (second row) text)) texts))
                                       (recall kernel vector audience :k 5)))))
        (when shown
          (%record kernel thought "stimulus" (mapcar #'first shown) task)
          (prompt-due-intentions kernel (mapcar #'first shown) audience))
        (when memories
          (append! kernel "memory.recalled" (obj "memory_ids" (mapcar #'first memories) "thought_id" thought)))
        (append (mapcar (lambda (text) (list text (estimate-tokens text))) texts)
                (mapcar (lambda (row)
                          ;; Where it came from, so it is never taken for first-hand experience;
                          ;; and first, before the text (Specter, v3-m2s, 2026-11-26: the date trailed
                          ;; 1,500 characters of present-tense prose and a week-old line read as news).
                          (let ((text (format nil "[~a] ~@[~a ~]~a" (or (memory-origin kernel (first row)) "a memory")
                                              (memory-record kernel (first row)) (memory-text-local kernel (first row) (second row)))))
                            (list text (estimate-tokens text))))
                        memories)
                (unless vector
                  (let ((note "(Remembering by meaning is unavailable just now; only what was named comes to mind.)"))
                    (list (list note (estimate-tokens note))))))))))

;;; At each tool call: what the agent's own action brings to mind

(defparameter *step-anchors-most* 2 "Most things one tool call brings to mind.")
(defparameter *step-note-chars* 2000
  "Most characters one tool call brings to mind, all its impressions together:
the result is what the step is for, and 10,000 characters of recollection once
sat beside a 3,000-character search result (operator, 2026-11-11).")

(define-step-note recollection-note (kernel thought-id name arguments prior result)
  (let* ((audience (getf (thought-row kernel thought-id) :audience))
         (cue (format nil "~a~%~a" (or arguments "") (subseq result 0 (min 4000 (length result)))))
         (already (recalled-in kernel thought-id))
         (anchors (remove-if (lambda (a) (member a already :test #'equal)) (%exact-anchors kernel cue)))
         (shown (%impressions kernel (subseq anchors 0 (min *step-anchors-most* (length anchors))) audience nil)))
    (when shown
      (%record kernel thought-id (format nil "step:~a" name) (mapcar #'first shown) cue)
      (prompt-due-intentions kernel (mapcar #'first shown) audience)
      (let ((text (format nil "~{~a~^~%~%~}" (mapcar #'second shown))))
        (if (<= (length text) *step-note-chars*)
            text
            (format nil "~a…~%(More is recalled about ~{~a~^ and ~}; ask recall if it matters here.)"
                    (subseq text 0 *step-note-chars*)
                    (mapcar (lambda (s) (let ((line (second s))) (string-trim " " (subseq line (min 15 (length line)) (max (min 15 (length line)) (or (position #\( line) (min 60 (length line))))))))
                            shown)))))))
