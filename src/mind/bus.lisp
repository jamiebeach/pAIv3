(in-package #:pai-v3.mind)

;;; The bus (docs/design/one-loop.md, stage 1; Dagney and Gemini, 2026-12-05).
;;; Signals reach the agent through places (the room, chat, mail...); the
;;; agent's own receptors turn what registers into percepts and publish them
;;; here. Only receptors write to the bus; places never do. In stage 1 the bus
;;; only records: the old paths still start thoughts, and nothing reads the bus
;;; yet but the dev peek, so we can see what the loop would see.
;;;
;;; A percept here is the lean observation envelope: a stable observation id
;;; (a retry is the same observation, recorded once), when it occurred and when
;;; it was received, the world epoch (this boot), the place it arrived through,
;;; the tier of its source (household or outside), whether it wants fast
;;; attention, and a measurement of closed tokens and bounded numbers only. No
;;; prose: speech and mail text stay where they are and the percept carries a
;;; reference (text_ref). Scratch, bounded, never the record.

(defparameter +bus-max-rows+ 5000 "Most percepts kept; the oldest go first.")

(define-projection "bus"
  :kind :inline
  :derivation :scratch
  :consumes ()
  :tables ("CREATE TABLE IF NOT EXISTS bus_percepts (seq INTEGER PRIMARY KEY AUTOINCREMENT, observation_id TEXT NOT NULL UNIQUE, receptor TEXT NOT NULL, kind TEXT NOT NULL, place TEXT NOT NULL, source_tier TEXT NOT NULL, wants_attention INTEGER NOT NULL, occurred_at TEXT NOT NULL, received_at TEXT NOT NULL, world_epoch TEXT NOT NULL, confidence REAL NOT NULL, measurement TEXT NOT NULL, local_response TEXT, episode_ref TEXT, text_ref TEXT)"
           "CREATE INDEX IF NOT EXISTS bus_percepts_kind_idx ON bus_percepts(kind,seq)")
  :reduce (lambda (db e) (declare (ignore db e))))

(defvar *world-epoch* nil "This boot's epoch: percepts from before a restart carry another.")

(defun world-epoch ()
  (or *world-epoch* (setf *world-epoch* (format nil "b~36r" (get-universal-time)))))

(defun %bus-token (v)
  "V as a closed token (letters, digits, . _ : - ; at most 48), or NIL."
  (when (and (stringp v) (plusp (length v)))
    (let ((s (string-downcase (subseq v 0 (min 48 (length v))))))
      (and (every (lambda (c) (or (alphanumericp c) (find c "._:-"))) s) s))))

(defun %bus-measurement (m)
  "M (an obj) kept to token keys with token, boolean or bounded number values."
  (let ((out (obj)))
    (when (hash-table-p m)
      (maphash (lambda (k v)
                 (let ((key (%bus-token k)))
                   (when key
                     (cond ((realp v) (setf (gethash key out) (max -1d9 (min 1d9 (float v 1d0)))))
                           ((or (eq v t) (eq v :false)) (setf (gethash key out) v))
                           ((%bus-token v) (setf (gethash key out) (%bus-token v)))))))
               m))
    out))

(defun bus-publish (kernel receptor kind &key observation-id (place "home") (source-tier "outside")
                                           wants-attention occurred-at (confidence 1d0) measurement
                                           local-response episode-ref text-ref)
  "One percept from RECEPTOR onto the bus. Returns its seq, or NIL when it was
not taken (a repeat of an observation already on the bus, or a malformed one).
SOURCE-TIER is household or outside; anything else is outside (fail closed)."
  (let ((receptor (%bus-token receptor)) (kind (%bus-token kind)) (place (or (%bus-token place) "unknown")))
    (when (and receptor kind)
      (let* ((now (iso8601 (now)))
             (oid (or (%bus-token observation-id)
                      (format nil "~a:~a:~a:~36r" receptor kind now (random 1000000))))
             (db (kernel-db kernel)))
        ;; Room pushes, mail polls and chat turns publish from different threads:
        ;; the check, the insert and the rowid are one step (Gemini, 2026-12-05).
        (bt:with-recursive-lock-held ((pai-v3.kernel::kernel-lock kernel))
         (with-transaction (db)
        (unless (sql-value db "SELECT 1 FROM bus_percepts WHERE observation_id=?1" oid)
          (sql-exec db "INSERT INTO bus_percepts(observation_id,receptor,kind,place,source_tier,wants_attention,occurred_at,received_at,world_epoch,confidence,measurement,local_response,episode_ref,text_ref) VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11,?12,?13,?14)"
                    oid receptor kind place
                    (if (equal source-tier "household") "household" "outside")
                    (if wants-attention 1 0)
                    (or (and (stringp occurred-at) occurred-at) now) now (world-epoch)
                    (max 0d0 (min 1d0 (float (or confidence 1) 1d0)))
                    (json-encode (%bus-measurement measurement))
                    (and local-response (json-encode (%bus-measurement local-response)))
                    (%bus-token episode-ref) (%bus-token text-ref))
          (let ((seq (sql-value db "SELECT last_insert_rowid()")))
            (sql-exec db "DELETE FROM bus_percepts WHERE seq<=?1" (- seq +bus-max-rows+))
            ;; Someone speaking to her wakes the loop at once (api/loop.lisp).
            (when wants-attention
              (let ((wake (find-symbol "LOOP-WAKE" "PAI-V3.API")))
                (when (and wake (fboundp wake)) (ignore-errors (funcall wake)))))
            seq))))))))

(defun bus-read (kernel &key (after 0) (limit 50))
  "Percepts after seq AFTER, oldest first, as objs."
  (mapcar (lambda (r)
            (destructuring-bind (seq oid receptor kind place tier wants occ rec epoch conf m lr ep tr) r
              (obj "seq" seq "observation_id" oid "receptor" receptor "kind" kind "place" place
                   "source_tier" tier "wants_attention" (if (eql wants 1) t :false)
                   "occurred_at" occ "received_at" rec "world_epoch" epoch "confidence" conf
                   "measurement" (or (ignore-errors (json-parse m)) (obj))
                   "local_response" (and lr (ignore-errors (json-parse lr)))
                   "episode_ref" ep "text_ref" tr)))
          (sql-rows (kernel-db kernel)
                    "SELECT seq,observation_id,receptor,kind,place,source_tier,wants_attention,occurred_at,received_at,world_epoch,confidence,measurement,local_response,episode_ref,text_ref FROM bus_percepts WHERE seq>?1 ORDER BY seq LIMIT ?2"
                    after (max 1 (min 500 limit)))))

(defun bus-by-observation-id (kernel observation-id)
  "Look up one recorded bus percept by its unique OBSERVATION-ID, or NIL."
  (when (and (stringp observation-id) (plusp (length observation-id)))
    (let ((r (sql-row (kernel-db kernel)
                      "SELECT seq,observation_id,receptor,kind,place,source_tier,wants_attention,occurred_at,received_at,world_epoch,confidence,measurement,local_response,episode_ref,text_ref FROM bus_percepts WHERE observation_id=?1 LIMIT 1"
                      observation-id)))
      (when r
        (destructuring-bind (seq oid receptor kind place tier wants occ rec epoch conf m lr ep tr) r
          (obj "seq" seq "observation_id" oid "receptor" receptor "kind" kind "place" place
               "source_tier" tier "wants_attention" (if (eql wants 1) t :false)
               "occurred_at" occ "received_at" rec "world_epoch" epoch "confidence" conf
               "measurement" (or (ignore-errors (json-parse m)) (obj))
               "local_response" (and lr (ignore-errors (json-parse lr)))
               "episode_ref" ep "text_ref" tr))))))

;;; Bounded in-memory payload store for event feeders (schedule, carried, forum,
;;; watch): keeps prose off the typed bus while passing prompt/metadata by ref.
(defvar *loop-event-lock* (bt:make-lock "loop-event-payloads"))
(defvar *loop-event-payloads* (make-hash-table :test #'equal))
(defvar *loop-event-order* '())
(defparameter +loop-event-max+ 200)

(defun queue-loop-event (kernel receptor kind &key observation-id (place "home") (source-tier "household")
                                                   (origin "noticing") (audience "operator")
                                                   source-event-id reason coalesce-key)
  "Store prose payload in bounded scratch memory and publish a clean typed
percept onto the bus referencing it by observation-id."
  (let* ((oid (or (%bus-token observation-id)
                  (format nil "~a:~a:~36r" receptor kind (random 1000000))))
         (payload (list :origin origin :audience audience
                        :source-event-id source-event-id
                        :reason reason :coalesce-key coalesce-key)))
    (bt:with-lock-held (*loop-event-lock*)
      (setf (gethash oid *loop-event-payloads*) payload)
      (push oid *loop-event-order*)
      (when (> (length *loop-event-order*) +loop-event-max+)
        (let ((old (car (last *loop-event-order*))))
          (setf *loop-event-order* (butlast *loop-event-order*))
          (remhash old *loop-event-payloads*))))
    (bus-publish kernel receptor kind
                 :observation-id oid :place place :source-tier source-tier
                 :wants-attention t :text-ref oid)))

(defun lookup-loop-event (observation-id)
  "Return the scratch payload plist for OBSERVATION-ID, or NIL."
  (when (stringp observation-id)
    (bt:with-lock-held (*loop-event-lock*)
      (gethash observation-id *loop-event-payloads*))))

(defun drop-loop-event (observation-id)
  "Remove the scratch payload for OBSERVATION-ID once consumed or absorbed."
  (when (stringp observation-id)
    (bt:with-lock-held (*loop-event-lock*)
      (remhash observation-id *loop-event-payloads*))))
