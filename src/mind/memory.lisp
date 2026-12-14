(in-package #:pai-v3.mind)

;;; Memory (agent doc §11; spec §13.2, §16.5, §16.7).
;;;
;;; Recall ranks by v2's exact cosine distance over nomic-embed-text
;;; vectors, kept in pgvector's binary send format so imported memories need
;;; no re-embedding. Embedding, vector encoding and the distance functions
;;; are the shared facility in vectors.lisp; memory is one of its sources.
;;; A half-precision unit copy of every vector picks the shortlist, and the
;;; exact cosine ranks it. Every query is filtered by what the audience may
;;; receive before anything is scored.

;;; Events and projection

(define-event-type "memory.formed"
  :schema (("memory_id" :string) ("kind" :string) ("content" :string)
           ("sensitivity" :string) ("owner" :string) ("strength" :number)
           ("topic" :string :optional) ("source_event_id" :integer :optional)))

(define-event-type "memory.embedded"
  :schema (("memory_id" :string) ("model" :string) ("vector" :string)))  ; base64url pgvector-send

(define-event-type "memory.recalled"
  :schema (("memory_ids" :array) ("thought_id" :integer :optional)))

;;; Un-keeping (Beta, 2026-11-22: a credential once kept as a memory came back
;;; on every recall, and nothing could remove it). A retired memory leaves the
;;; memory tables, its text and its vector, so no recall can bring it to mind
;;; again, and a rebuild replays the retirement. The ledger still records that
;;; it was formed and retired, as it records everything; only a privileged
;;; operator tool could rewrite that, and none does.
(define-event-type "memory.retired"
  :schema (("memory_id" :string) ("reason" :string)))

(defun %reduce-memory (db e)
  (let ((p (event-payload e)))
    (flet ((f (k) (obj-get p k)))
      (let ((type (event-type e)))
        (cond
          ((string= type "memory.formed")
           (unless (valid-sensitivity-p (f "sensitivity"))
             (error "Unknown sensitivity ~s" (f "sensitivity")))
           (sql-exec db "INSERT INTO memory_nodes(id,kind,content,sensitivity,owner,topic,strength,created_at,source_event_id) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9)"
                     (f "memory_id") (f "kind") (f "content") (f "sensitivity") (f "owner")
                     (f "topic") (coerce (f "strength") 'double-float) (event-at e) (f "source_event_id")))
          ((string= type "memory.embedded")
           (let ((vector (base64url-decode (f "vector"))))
             (sql-exec db "UPDATE memory_nodes SET retrieval_embedding=?2,embedding_model=?3 WHERE id=?1"
                       (f "memory_id") vector (f "model"))
             (sql-exec db "INSERT INTO memory_vectors(id,sensitivity,vec) SELECT id,sensitivity,?2 FROM memory_nodes WHERE id=?1 ON CONFLICT(id) DO UPDATE SET vec=excluded.vec"
                       (f "memory_id") (unit-vector-octets (decode-vector vector)))))
          ((string= type "memory.retired")
           (sql-exec db "DELETE FROM memory_vectors WHERE id=?1" (f "memory_id"))
           (sql-exec db "DELETE FROM memory_nodes WHERE id=?1" (f "memory_id")))
          ((string= type "memory.recalled")
           ;; Revisiting a memory strengthens it a little (§16.7).
           (dolist (id (f "memory_ids"))
             (sql-exec db "UPDATE memory_nodes SET strength=min(1.0,strength+0.02),recalled=recalled+1 WHERE id=?1" id))))))))

(define-projection "memory"
  :kind :inline
  :consumes ("memory.formed" "memory.embedded" "memory.recalled" "memory.retired")
  :tables ("CREATE TABLE IF NOT EXISTS memory_nodes (id TEXT PRIMARY KEY, kind TEXT NOT NULL, content TEXT NOT NULL, sensitivity TEXT NOT NULL, owner TEXT NOT NULL, topic TEXT, strength REAL NOT NULL, recalled INTEGER NOT NULL DEFAULT 0, created_at TEXT NOT NULL, source_event_id INTEGER, retrieval_embedding BLOB, embedding_model TEXT)"
           "CREATE INDEX IF NOT EXISTS memory_nodes_sensitivity_idx ON memory_nodes(sensitivity,created_at)"
           ;; Memories not yet embedded, found cheaply by the backfill.
           "CREATE INDEX IF NOT EXISTS memory_nodes_unembedded_idx ON memory_nodes(coalesce(embedding_model,''))"
           ;; Scoring copy: unit-length native float32, one compact row per
           ;; memory so a recall scan reads only vectors.
           "CREATE TABLE IF NOT EXISTS memory_vectors (id TEXT PRIMARY KEY, sensitivity TEXT NOT NULL, vec BLOB NOT NULL)"
           "CREATE INDEX IF NOT EXISTS memory_vectors_sensitivity_idx ON memory_vectors(sensitivity)")
  :entity (lambda (e) (obj-get (event-payload e) "memory_id"))
  :reduce #'%reduce-memory)

;;; Embedding (Ollama /api/embed); transport injectable for tests.

(defun form-memory (kernel &key id kind content (sensitivity "operator-only") (owner "operator")
                                (strength 0.5) topic source-event-id)
  "Form a memory and queue its embedding. Sensitivity defaults to the most
restrictive class when the caller does not know better."
  ;; From the system's random source: Lisp's RANDOM starts from the same
  ;; state in every process, so its ids repeat after a restart (bead v3-clp.2.1).
  (let ((id (or id (format nil "m-~a" (base64url-encode (ironclad:random-data 12))))))
    (append! kernel "memory.formed"
             (obj "memory_id" id "kind" kind "content" content "sensitivity" sensitivity
                  "owner" owner "strength" strength "topic" topic "source_event_id" source-event-id))
    (request-embedding kernel "memory" id)
    id))

;;; Memories are embedded through the shared facility (vectors.lisp).

(define-embedding-source "memory"
  :missing (lambda (kernel batch)
             (mapcar #'first (sql-rows (kernel-db kernel)
                                       "SELECT id FROM memory_nodes WHERE coalesce(embedding_model,'')=?1 LIMIT ?2" "" batch)))
  :text (lambda (kernel id)
          (sql-value (kernel-db kernel) "SELECT content FROM memory_nodes WHERE id=?1 LIMIT 1" id))
  :record (lambda (kernel id model vector)
            (append! kernel "memory.embedded"
                     (obj "memory_id" id "model" model "vector" (base64url-encode vector)))))

;;; Recall



(defun recall (kernel query-vector audience &key (k 12) (strength-weight 0.1) (pool 48))
  "Top-K memories for QUERY-VECTOR (pgvector-encoded) that AUDIENCE may
receive, as (id content distance strength). Every eligible memory is scored
on its half-precision copy; the POOL nearest are re-scored with v2's exact
cosine on the original vectors and ranked with a small strength term. The
distances returned are exact."
  (let* ((allowed (sensitivities-for kernel audience))
         (nearest (nearest-vectors kernel "memory_vectors" "sensitivity" allowed query-vector :pool pool)))
    (subseq
     (sort (loop for (id d) in nearest
                 for (content strength exact) = (sql-row (kernel-db kernel)
                                                         "SELECT content,strength,pai_cosine_distance(retrieval_embedding,?2) FROM memory_nodes WHERE id=?1 LIMIT 1"
                                                         id query-vector)
                 collect (list id content (or exact d) strength))
           #'< :key (lambda (row) (- (third row) (* strength-weight (fourth row)))))
     0 (min k (length nearest)))))

(defun recent-memories-near (kernel query-vector audience &key (hours 48) (k 4) (pool 40) (max-distance 0.55d0))
  "Up to K memories formed within the last HOURS that AUDIENCE may receive,
ranked by exact cosine distance to QUERY-VECTOR (nearest first) and filtered
by MAX-DISTANCE. Returns (id content distance strength created-at source-event-id).
Bead v3-bo0: gives same-day/recent memories a direct temporal-semantic path
without dumping unrelated recent noise."
  (let* ((allowed (sensitivities-for kernel audience))
         (since (iso8601 (- (now) (* hours 3600))))
         (rows (when (and allowed query-vector)
                 (apply #'sql-rows (kernel-db kernel)
                        (format nil "SELECT id,content,strength,created_at,source_event_id,pai_cosine_distance(retrieval_embedding,?1) FROM memory_nodes WHERE sensitivity IN (~a) AND created_at>=?2 AND retrieval_embedding IS NOT NULL ORDER BY created_at DESC LIMIT ?3"
                                (%in-list 4 (length allowed)))
                        query-vector since pool allowed)))
         (scored (loop for (id content strength created-at source-event-id d) in rows
                       when (and (realp d) (<= d max-distance))
                         collect (list id content d strength created-at source-event-id))))
    (subseq (sort scored #'< :key #'third) 0 (min k (length scored)))))

(defparameter *withheld-threshold* 0.35d0
  "Cosine distance under which a withheld memory counts as relevant enough to
mention that restricted information exists. Tuned for nomic-embed-text.")

(define-setting "memory.withheld_threshold"
  :type :number :min 0 :max 1 :group "Memory" :changed-by (:agent :min 0.2 :max 0.6)
  :default *withheld-threshold*
  :description "How close a restricted memory must be to the question before I say restricted information exists (cosine distance; lower is stricter).")

(defun memory-origin (kernel memory-id)
  "Where MEMORY-ID came from, said plainly, so a recalled memory is never
mistaken for the agent's own first-hand experience: when it was formed,
and from what (a message the operator sent, a reply of mine, an episode,
something I chose to remember)."
  (let ((row (sql-row (kernel-db kernel) "SELECT kind,owner,created_at FROM memory_nodes WHERE id=?1 LIMIT 1" memory-id)))
    (when row
      (destructuring-bind (kind owner at) row
        ;; Said relative to today: a bare date beside "tonight" was still read as tonight.
        (format nil "a memory from ~a, ~a~@[~a~]"
                (let ((date (or (ignore-errors (subseq (local-stamp kernel at) 0 14)) (subseq at 0 10)))
                      (days (ignore-errors (local-days-ago kernel at))))
                  (case days
                    ((nil) date) (0 (format nil "today (~a)" date)) (1 (format nil "yesterday (~a)" date))
                    (t (format nil "~d days ago (~a)" days date))))
                (cond ((search "-user-" memory-id)
                       (format nil "of a message from ~a" (setting kernel "operator.name")))
                      ((or (search "-agent-" memory-id) (search "-assistant-" memory-id)) "of something I said")
                      ((equal kind "episode") "of a conversation")
                      ((equal owner "self") (format nil "~a I kept" (string-downcase kind)))
                      (t (string-downcase kind)))
                (let ((days (ignore-errors (local-days-ago kernel at))))
                  (and days (plusp days) "; time words in it such as tonight or tomorrow meant then, not now")))))))

(defun memory-text-local (kernel memory-id text)
  "A memory's TEXT with the UTC times written into it said in the operator's
time, dated by when the memory was formed. Read-time only."
  (localize-utc-times kernel text (sql-value (kernel-db kernel) "SELECT created_at FROM memory_nodes WHERE id=?1 LIMIT 1" memory-id)))

(defun memory-strength (kernel memory-id)
  "MEMORY-ID's strength (0 to 1), or NIL."
  (sql-value (kernel-db kernel) "SELECT strength FROM memory_nodes WHERE id=?1 LIMIT 1" memory-id))

(defun withheld-topics (kernel query-vector audience &key (threshold (setting kernel "memory.withheld_threshold")))
  "Topic labels of closely matching memories AUDIENCE may not receive."
  (let ((excluded (set-difference (sensitivities-for kernel "operator")
                                  (sensitivities-for kernel audience) :test #'string=)))
    (when excluded
      (remove-duplicates
       (mapcar #'first
               (apply #'sql-rows (kernel-db kernel)
                      (format nil "SELECT coalesce(n.topic,n.sensitivity) FROM memory_vectors v JOIN memory_nodes n ON n.id=v.id WHERE v.sensitivity IN (~a) AND pai_unit_distance(v.vec,?1) < ?2 LIMIT 5"
                              (%in-list 3 (length excluded)))
                      (%query-unit query-vector) threshold excluded))
       :test #'equal))))

;;; Context slot sources

(define-slot-source :restricted (kernel request max)
  (let* ((aud (getf request :audience))
         (eff (if (fboundp 'effective-recall-audience)
                  (effective-recall-audience kernel aud)
                  aud))
         (topics (withheld-topics kernel (embed (or (getf request :query) (getf request :task)) kernel) eff)))
    (append
     (mapcar (lambda (topic)
               (let ((text (format nil "I hold information about ~a that is not for this audience." topic)))
                 (list text (estimate-tokens text))))
             topics)
     (let ((elsewhere (conversations-elsewhere kernel aud)))
       (when elsewhere
         (let ((text (format nil "Elsewhere lately I talked ~{~a~^; ~}. What was said there is not shown here: not finding something here is not the same as not having it."
                             elsewhere)))
           (list (list text (estimate-tokens text)))))))))

(defparameter *elsewhere-hours* 24 "How far back a conversation in another place is named.")

(defun conversations-elsewhere (kernel audience &key (now (now)))
  "Her other recent conversations, by who and where and when only, as lines
like \"with Sam in web chat 5 hours ago\". A thought sees only its own
audience's dialogue, so without this the absence of a thing here reads as its
absence from her records (Aria, 12-13: asked in the room about a picture she
had described to the operator in web chat that afternoon, she said nothing in
her records showed it)."
  (loop for (aud channel speaker at) in
          (sql-rows (kernel-db kernel)
                    "SELECT audience,channel,speaker,max(at) FROM working_dialogue WHERE kind=?1 AND audience<>?2 AND at>=?3 GROUP BY audience ORDER BY max(at) DESC LIMIT 3"
                    "turn" (or audience "") (iso8601 (- now (* 3600 *elsewhere-hours*))))
        for seconds = (- now (or (ignore-errors (parse-iso8601 at)) now))
        collect (format nil "with ~a ~a ~a"
                        (or speaker "someone")
                        (cond ((and (stringp aud) (> (length aud) 5) (string= "room:" aud :end2 5)) "in the shared room")
                              ((equal channel "room") "in the room")
                              (t (format nil "in ~a chat" (or channel "a private"))))
                        (cond ((< seconds 120) "just now")
                              ((< seconds 7200) (format nil "~d minutes ago" (round seconds 60)))
                              (t (format nil "~d hours ago" (round seconds 3600)))))))
