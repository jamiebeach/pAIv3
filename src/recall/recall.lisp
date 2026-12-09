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
  :type :number :min 0 :max 1 :default 0.38d0 :group "Memory"
  :description "How close in meaning a fact or interaction must be to a cue to bring what it names to mind (cosine distance; lower is stricter). Start strict and loosen on evidence.")
(define-setting "recall.recent_hours"
  :type :integer :min 1 :max 168 :default 48 :group "Memory"
  :description "How many hours back same-day/recent memories are scanned for temporal-semantic recall (bead v3-bo0).")
(define-setting "recall.recent_k"
  :type :integer :min 0 :max 10 :default 4 :group "Memory"
  :description "Most recent memories (within recall.recent_hours) ranked by semantic relevance to feed into recollection fusion.")
(define-setting "recall.recent_max_distance"
  :type :number :min 0 :max 1 :default 0.55d0 :group "Memory"
  :description "Maximum cosine distance for a recent memory to enter temporal-semantic recollection.")
(define-setting "recall.max_items"
  :type :integer :min 1 :max 20 :default 10 :group "Memory"
  :description "Most fused memory/experience items emitted in :recollection alongside impressions.")

(define-event-type "recall.recollected"
  :schema (("thought_id" :integer :optional) ("hook" :string) ("anchors" :array :optional) ("cue" :string)
           ("signals" :object :optional)))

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

(defun %record (kernel thought-id hook anchors cue &optional signals)
  (append! kernel "recall.recollected"
           (obj "thought_id" thought-id "hook" hook "anchors" anchors
                "cue" (let ((c (substitute #\Space #\Newline cue))) (subseq c 0 (min 300 (length c))))
                "signals" signals)))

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

;;; Multi-signal cue construction and RRF fusion (bead v3-bo0)

(defparameter *recall-stopwords*
  '("the" "and" "for" "that" "this" "with" "from" "have" "has" "had" "been" "were" "was" "are"
    "what" "when" "where" "which" "who" "whom" "why" "how" "about" "into" "onto" "over" "under"
    "just" "your" "yours" "you" "they" "them" "their" "then" "there" "these" "those" "here"
    "would" "could" "should" "will" "shall" "might" "must" "can" "cannot" "don" "doesn" "didn"
    "some" "more" "most" "very" "much" "many" "also" "too" "still" "well" "really" "actually"
    "like" "just" "only" "even" "back" "out" "now" "than" "but" "not" "yes" "yeah" "okay"
    "hey" "hello" "good" "morning" "evening" "night" "thanks" "thank" "please" "sorry"
    "think" "thought" "know" "knew" "feel" "felt" "say" "said" "tell" "told" "ask" "asked"
    "going" "doing" "being" "make" "made" "take" "took" "give" "gave" "look" "looked"
    "right" "thing" "things" "something" "anything" "nothing" "everything" "someone" "everyone")
  "High-frequency words stripped when building the passive lexical FTS5 cue.")

(defun %strip-dialogue-prefix (text)
  "Remove leading '[stamp channel] Speaker: ' from a rendered dialogue line so
timestamps and headers do not dilute embeddings or lexical queries."
  (let* ((s (or text ""))
         (bracket (search "] " s))
         (after-bracket (if bracket (subseq s (+ bracket 2)) s))
         (colon (search ": " after-bracket)))
    (string-trim '(#\Space #\Newline #\Tab)
                 (if (and colon (< colon 40))
                     (subseq after-bracket (+ colon 2))
                     after-bracket))))

(defun %semantic-cue (task dialogue-rows &key (max-chars 600))
  "Build a multi-turn semantic cue combining TASK (first, highest weight) with
the bodies of the last 2-3 non-notice dialogue rows, capped at MAX-CHARS."
  (let* ((clean-task (string-trim '(#\Space #\Newline #\Tab) (or task "")))
         (task-part (if (> (length clean-task) 350) (subseq clean-task 0 350) clean-task))
         (human-rows (remove-if (lambda (r) (equal "notice" (dialogue-row-kind r))) dialogue-rows))
         (tail (last human-rows 3))
         (parts (remove-if (lambda (s) (or (zerop (length s)) (search s task-part :test #'char-equal)))
                           (mapcar (lambda (r) (%strip-dialogue-prefix (dialogue-row-text r))) tail)))
         (combined (if parts
                       (format nil "~a~%~{~a~^ ~}" task-part parts)
                       task-part)))
    (if (> (length combined) max-chars)
        (subseq combined 0 max-chars)
        combined)))

(defun %lexical-query (task dialogue-rows &key (max-terms 6))
  "Extract up to MAX-TERMS salient content words from TASK and the latest
non-notice dialogue row for passive FTS5 experience search."
  (let* ((human-rows (remove-if (lambda (r) (equal "notice" (dialogue-row-kind r))) dialogue-rows))
         (latest (and human-rows (%strip-dialogue-prefix (dialogue-row-text (car (last human-rows))))))
         (source (format nil "~a ~@[~a~]" (or task "") latest))
         (terms '()))
    (loop with start = 0
          for end = (position-if-not #'alphanumericp source :start start)
          for word = (string-downcase (subseq source start (or end (length source))))
          when (and (>= (length word) 3)
                    (some #'alpha-char-p word)
                    (not (member word *recall-stopwords* :test #'string=))
                    (not (member word terms :test #'string=)))
            do (push word terms)
          while (and end (< (length terms) max-terms))
          do (setf start (1+ end)))
    (when terms
      (format nil "~{~a~^ ~}" (nreverse terms)))))

(defun %lexical-experience (kernel query audience dialogue-ids &key (limit 8))
  "Passive FTS5 experience matches for QUERY that AUDIENCE may see, excluding
turns already in DIALOGUE-IDS and noisy internal thought fragments."
  (when (and (stringp query) (plusp (length query)))
    (let* ((raw (ignore-errors (search-experience kernel query audience
                                                  :limit (+ limit (length dialogue-ids) 6))))
           (kept (loop for row in raw
                       for (kind at snippet ref event-id) = row
                       unless (or (equal kind "thought")
                                  (and (integerp event-id) (member event-id dialogue-ids :test #'=)))
                         collect row)))
      (subseq kept 0 (min limit (length kept))))))

(defun %recency-bonus (iso)
  "Small RRF score boost for recent memories/experiences (<12h or <48h)."
  (let ((ts (and (stringp iso) (ignore-errors (parse-iso8601 iso)))))
    (if (null ts)
        0.0d0
        (let ((hours (/ (max 0 (- (now) ts)) 3600.0d0)))
          (cond ((< hours 12.0d0) 0.008d0)
                ((< hours 48.0d0) 0.004d0)
                (t 0.0d0))))))

(defun %render-memory-row (kernel id content)
  "Render a recalled memory with origin and relative age leading (v3-m2s)."
  (let ((origin (memory-origin kernel id)))
    (when origin
      (format nil "[~a] ~@[~a ~]~a"
              origin (memory-record kernel id) (memory-text-local kernel id content)))))

(defun %fuse-recollection (kernel semantic-rows temporal-rows lexical-rows impression-texts max-items)
  "Combine semantic, temporal-semantic, and lexical-FTS5 candidates via
Reciprocal Rank Fusion (k=60), deduplicating against IMPRESSION-TEXTS and
merging overlapping memory IDs. Returns (values rendered-items memory-ids)."
  (let ((scores (make-hash-table :test 'equal))
        (entries (make-hash-table :test 'equal))
        (k 60.0d0))
    (flet ((in-impressions-p (text)
             (and (stringp text) (plusp (length text))
                  (some (lambda (imp) (search text imp)) impression-texts)))
           (add-score (key delta payload)
             (incf (gethash key scores 0.0d0) delta)
             (unless (gethash key entries)
               (setf (gethash key entries) payload))))
      ;; Channel A: Semantic vector memories (id content distance strength)
      (loop for row in semantic-rows for rank from 1
            for (id content d nil) = row
            unless (in-impressions-p content)
              do (add-score (cons "mem" id)
                            (+ (/ 1.0d0 (+ k rank))
                               (if (and (realp d) (< d 0.35d0)) 0.005d0 0.0d0))
                            (list :mem id content)))
      ;; Channel B: Temporal-semantic recent memories (id content distance strength created-at source-event-id)
      (loop for row in temporal-rows for rank from 1
            for (id content d nil created-at nil) = row
            unless (in-impressions-p content)
              do (add-score (cons "mem" id)
                            (+ (/ 1.1d0 (+ k rank))
                               (%recency-bonus created-at)
                               (if (and (realp d) (< d 0.35d0)) 0.004d0 0.0d0))
                            (list :mem id content)))
      ;; Channel C: Lexical FTS5 experiences (kind at snippet ref event-id)
      (loop for row in lexical-rows for rank from 1
            for (kind at snippet ref event-id) = row
            do (cond
                 ((and (equal kind "memory") (stringp ref) (plusp (length ref)))
                  (let ((full (sql-value (kernel-db kernel) "SELECT content FROM memory_nodes WHERE id=?1 LIMIT 1" ref)))
                    (when (and full (not (in-impressions-p full)))
                      (add-score (cons "mem" ref)
                                 (+ (/ 0.85d0 (+ k rank)) (%recency-bonus at))
                                 (list :mem ref full)))))
                 ((not (in-impressions-p snippet))
                  (add-score (cons "exp" event-id)
                             (+ (/ 0.85d0 (+ k rank)) (%recency-bonus at))
                             (list :exp kind at snippet))))))
    (let* ((ranked (sort (loop for key being the hash-keys of scores
                               collect (cons (gethash key scores) (gethash key entries)))
                         #'> :key #'car))
           (top (subseq ranked 0 (min max-items (length ranked))))
           (items '())
           (mem-ids '()))
      (dolist (pair top)
        (destructuring-bind (tag . data) (cdr pair)
          (cond
            ((eq tag :mem)
             (let ((rendered (%render-memory-row kernel (first data) (second data))))
               (when rendered
                 (push (first data) mem-ids)
                 (push (list rendered (estimate-tokens rendered)) items))))
            ((eq tag :exp)
             (destructuring-bind (kind at snippet) data
               (let ((rendered (format nil "[from ~a, ~a] ~a" kind (%ago kernel at) (%clip snippet 320))))
                 (push (list rendered (estimate-tokens rendered)) items)))))))
      (values (nreverse items) (nreverse mem-ids)))))

;;; At a stimulus: what comes to mind as a thought starts

(define-slot-source :recollection (kernel request max)
  (let* ((audience (getf request :audience))
         ;; When Stage 4 loop.context is active and every hearer is household,
         ;; passive recall may draw on operator memories/experience while still
         ;; building the cue from the live conversation in AUDIENCE.
         (recall-aud (if (fboundp 'effective-recall-audience)
                         (effective-recall-audience kernel audience)
                         audience))
         (thought (getf request :thought-id))
         (task (or (getf request :query) (getf request :task) ""))
         (dialogue-rows (recent-dialogue kernel audience :token-budget 600 :max-rows 4))
         (dialogue-ids (mapcar #'dialogue-row-event-id dialogue-rows))
         (recent (format nil "~{~a~%~}" (mapcar #'dialogue-row-text dialogue-rows)))
         (sem-cue (%semantic-cue task dialogue-rows))
         (vector (ignore-errors (embed sem-cue kernel)))
         (already (recalled-in kernel thought))
         (most (setting kernel "recall.anchors_per_cue")))
    (multiple-value-bind (exact named) (%exact-anchors kernel (format nil "~a~%~a" task recent))
      (let* ((anchors (remove-if (lambda (a) (member a already :test #'equal))
                                 (remove-duplicates (append exact (and vector (%associated-anchors kernel vector recall-aud)))
                                                    :test #'equal :from-end t)))
             (shown (%impressions kernel (subseq anchors 0 (min most (length anchors))) recall-aud
                                  (open-worlds-for kernel named)))
             (texts (mapcar #'second shown))
             (semantic (and vector (recall kernel vector recall-aud :k 10)))
             (recent-k (setting kernel "recall.recent_k"))
             (temporal (and vector (plusp recent-k)
                            (recent-memories-near kernel vector recall-aud
                                                  :hours (setting kernel "recall.recent_hours")
                                                  :k recent-k
                                                  :max-distance (setting kernel "recall.recent_max_distance"))))
             (lex-q (%lexical-query task dialogue-rows))
             (lexical (%lexical-experience kernel lex-q recall-aud dialogue-ids :limit 8)))
        (multiple-value-bind (fused-items mem-ids)
            (%fuse-recollection kernel semantic temporal lexical texts (setting kernel "recall.max_items"))
          (when (or shown fused-items)
            (%record kernel thought "stimulus" (mapcar #'first shown) task
                     (obj "impressions" (length shown)
                          "semantic" (length semantic)
                          "temporal" (length temporal)
                          "lexical" (length lexical)))
            (when shown
              (prompt-due-intentions kernel (mapcar #'first shown) recall-aud)))
          (when mem-ids
            (append! kernel "memory.recalled" (obj "memory_ids" mem-ids "thought_id" thought)))
          (append (mapcar (lambda (text) (list text (estimate-tokens text))) texts)
                  (let* ((low-cue (string-downcase (format nil "~a ~a" task recent)))
                         (cur-place (ignore-errors (obj-get (public-body-state kernel) "place"))))
                    (loop for pl in (ignore-errors (spatial-known-places kernel :limit 12))
                          for matched = (or (search (string-downcase pl) low-cue)
                                            (and (equal pl +shared-room-place+)
                                                 (or (search "shared room" low-cue)
                                                     (search "bulletin board" low-cue)
                                                     (search "the room" low-cue))))
                          for rec = (when (and matched (not (equal pl cur-place)))
                                      (ignore-errors (render-place-recall kernel pl)))
                          when rec collect (list rec (estimate-tokens rec))))
                  fused-items
                  (unless vector
                    (let ((note "(Remembering by meaning is unavailable just now; only what was named or matched by words comes to mind.)"))
                      (list (list note (estimate-tokens note)))))))))))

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
