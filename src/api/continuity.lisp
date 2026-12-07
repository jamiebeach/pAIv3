(in-package #:pai-v3.api)

;;; The restart receipt (beads v3-snn, v3-y1c; Phase 0 of docs/design/
;;; continuity-and-becoming.md, Gemini's design reviewed by the crew,
;;; 2026-11-21). A restart used to pass in silence: a container recreated, new
;;; code loaded, and nothing told the agent (Beta, Gamma: "the image swap last
;;; night recreated your containers and nothing told you so"). At every boot:
;;;
;;;  - the newest ledger rows are checked against their own hashes, and every
;;;    row written since the last receipt's checked head (up to 512), so the
;;;    check is incremental and boot stays fast (REL-2); each receipt records
;;;    the head it verified, which is the checkpoint for the next boot;
;;;  - the agent fingerprints what it actually booted with (its source, the
;;;    container's system packages, each plugin, its avatar files) and compares
;;;    it with the previous boot, so every way it is updated shows, whatever
;;;    did the updating;
;;;  - one continuity.receipt is recorded, and its line is put at the head of
;;;    the first thought for the operator after the restart (where the replay
;;;    bench showed a thing is acted on, not read past), for every step of that
;;;    thought; inspect what=continuity reads the latest receipts on demand.
;;;
;;; Said plainly, as the crew asked: this is provenance, a checked record of
;;; what carried over. It is not a lived crossing of the gap.

(define-event-type "continuity.receipt"
  :schema (("boot_id" :string) ("previous_boot_id" :string :optional) ("gap_seconds" :integer)
           ("head_seq" :integer) ("head_event_id" :integer) ("head_hash_prefix" :string)
           ("integrity_status" :string) ("checked_rows" :integer) ("checked_from_seq" :integer)
           ("carried_counts" :object) ("fingerprint" :object)
           ("deploy_status" :string) ("deploy_diff" :array :optional)   ; absent when nothing changed
           ;; Boots whose receipts never reached a thought (Alpha, Gamma, Beta:
           ;; two restarts before one thought for the operator lost the first), and
           ;; what changed since the last receipt that did reach one.
           ("superseded" :array :optional) ("superseded_count" :integer :optional)
           ("diff_since_delivered" :array :optional)))
(define-event-type "continuity.receipt.delivered"
  :schema (("boot_id" :string) ("thought_id" :integer)))   ; thought_id 0: superseded by a later boot

(define-projection "continuity"
  :kind :inline
  :consumes ("continuity.receipt" "continuity.receipt.delivered")
  :tables ("CREATE TABLE IF NOT EXISTS continuity_receipts (boot_id TEXT PRIMARY KEY, event_id INTEGER NOT NULL, at TEXT NOT NULL, payload TEXT NOT NULL, delivered_to INTEGER)"
           "CREATE INDEX IF NOT EXISTS continuity_receipts_event_idx ON continuity_receipts(event_id)"
           "CREATE INDEX IF NOT EXISTS continuity_receipts_delivered_idx ON continuity_receipts(delivered_to,event_id)")
  :reduce (lambda (db e)
            (let ((p (event-payload e)))
              (if (string= (event-type e) "continuity.receipt")
                  (sql-exec db "INSERT OR IGNORE INTO continuity_receipts(boot_id,event_id,at,payload) VALUES(?1,?2,?3,?4)"
                            (obj-get p "boot_id") (event-id e) (event-at e) (json-encode p))
                  (sql-exec db "UPDATE continuity_receipts SET delivered_to=?2 WHERE boot_id=?1 AND delivered_to IS NULL"
                            (obj-get p "boot_id") (obj-get p "thought_id"))))))

;;; The ledger check

(defparameter *receipt-tail-rows* 64 "Newest rows checked at every boot.")
(defparameter *receipt-max-catch-up* 512 "Most rows past the last checked head checked at one boot.")

(defun %latest-receipt (kernel)
  (let ((json (sql-value (kernel-db kernel) "SELECT payload FROM continuity_receipts ORDER BY event_id DESC LIMIT 1")))
    (and json (json-parse json))))

(defun verify-ledger-tail (kernel &optional previous)
  "Check rows against their stored hashes: the newest *receipt-tail-rows*, and
those past PREVIOUS's checked head, up to *receipt-max-catch-up*. Returns
(values status rows-checked first-bad-seq checked-from)."
  (let* ((db (kernel-db kernel)) (me (kernel-agent-id kernel))
         (head (or (sql-value db "SELECT max(storage_sequence) FROM pai_events WHERE agent_id=?1" me) 0))
         (since (and previous (obj-get previous "head_seq")))
         (from (if (and (integerp since) (> head since))
                   (max (1+ since) (- head *receipt-max-catch-up* -1))
                   (max 1 (- head *receipt-tail-rows* -1))))
         (from (min from (max 1 (- head *receipt-tail-rows* -1))))
         (behind (and (integerp since) (> (- head since) *receipt-max-catch-up*)))
         (checked 0) (bad nil))
    (dolist (r (sql-rows db "SELECT storage_sequence,event_json,integrity_hash FROM pai_events WHERE agent_id=?1 AND storage_sequence>=?2 ORDER BY storage_sequence LIMIT 2000"
                         me from))
      (incf checked)
      (unless (or bad (equal (pai-v3.kernel::sha256-hex (second r)) (third r)))
        (setf bad (first r))))
    (values (cond (bad "mismatch") (behind "tail_verified") (t "verified")) checked bad from)))

;;; What the agent booted with

(defun %file-digest (path)
  (and (probe-file path)
       (subseq (ironclad:byte-array-to-hex-string (ironclad:digest-file :sha256 path)) 0 16)))

(defun %tree-digest (root &key (types '("lisp" "asd" "js" "html" "css")))
  "A digest of ROOT's source files (names and contents), or NIL when there is none."
  (let ((files (sort (remove-if-not (lambda (f) (member (pathname-type f) types :test #'equal))
                                    (directory (merge-pathnames "**/*.*" root)))
                     #'string< :key #'namestring)))
    (when files
      (let ((d (ironclad:make-digest :sha256)))
        (dolist (f files)
          (ironclad:update-digest d (babel:string-to-octets (enough-namestring f root) :encoding :utf-8))
          (with-open-file (in f :element-type '(unsigned-byte 8))
            (let ((buf (make-array (file-length in) :element-type '(unsigned-byte 8))))
              (read-sequence buf in)
              (ironclad:update-digest d buf))))
        (subseq (ironclad:byte-array-to-hex-string (ironclad:produce-digest d)) 0 16)))))

(defun boot-fingerprint ()
  "What this process booted with: its source, the container's packages, each
plugin (its build line when it has one, else its source digest), the avatar files."
  (let ((plugins (obj)))
    (dolist (dir (ignore-errors (directory (merge-pathnames "*/" (plugins-directory)))))
      (let* ((name (car (last (pathname-directory dir))))
             (build (merge-pathnames "www/build.txt" dir)))
        (setf (gethash name plugins)
              (or (and (probe-file build)
                       (let ((line (ignore-errors (uiop:read-file-line build))))
                         (and (stringp line) (plusp (length line))
                              (subseq line 0 (or (position #\Space line) (length line))))))
                  (%tree-digest dir)
                  "present"))))
    (obj "source" (or (%tree-digest (asdf:system-relative-pathname "pai-v3" "src/")) "unknown")
         ;; The git commit this copy was deployed from, as the deploy stamped it
         ;; (tools/dev-agent.sh), so a receipt can be matched to a commit (Angel).
         "commit" (or (ignore-errors (let ((line (uiop:read-file-line (asdf:system-relative-pathname "pai-v3" "COMMIT"))))
                                       (and (plusp (length line)) line)))
                      :null)
         "system" (or (%file-digest "/var/lib/dpkg/status") "unknown")
         "plugins" plugins
         "avatar_model" (or (%file-digest (merge-pathnames "avatar-model.vrm" (user-homedir-pathname))) :null)
         "wardrobe" (or (%file-digest (merge-pathnames "avatar-wardrobe/manifest.json" (user-homedir-pathname))) :null))))

(defun %fingerprint-diff (old new)
  "What changed between two fingerprints, as short phrases."
  (let ((out '()))
    (flet ((note (what a b) (unless (equal (json-encode a) (json-encode b)) (push (format nil "~a ~a -> ~a" what (or a "none") (or b "none")) out))))
      (when (hash-table-p old)
        (note "my commit" (obj-get old "commit") (obj-get new "commit"))
        (note "my source" (obj-get old "source") (obj-get new "source"))
        (note "the container's system" (obj-get old "system") (obj-get new "system"))
        (note "my avatar model" (obj-get old "avatar_model") (obj-get new "avatar_model"))
        (note "my wardrobe" (obj-get old "wardrobe") (obj-get new "wardrobe"))
        (let ((po (or (obj-get old "plugins") (obj))) (pn (or (obj-get new "plugins") (obj))))
          (maphash (lambda (k v) (note (format nil "plugin ~a" k) (obj-get po k) v)) pn)
          (maphash (lambda (k v) (declare (ignore v)) (unless (nth-value 1 (gethash k pn)) (push (format nil "plugin ~a removed" k) out))) po))))
    (nreverse out)))

(defun %carried-counts (kernel)
  (let ((db (kernel-db kernel)))
    (flet ((n (sql) (or (ignore-errors (sql-value db sql)) 0)))
      (obj "carried" (n "SELECT count(*) FROM carried_items WHERE state='open' LIMIT 1")
           "concerns" (n "SELECT count(*) FROM concerns WHERE status='open' LIMIT 1")
           "thoughts" (n "SELECT count(*) FROM thoughts LIMIT 1")))))

(defun record-boot-receipt (kernel &key (fingerprint (boot-fingerprint)))
  "Check the ledger's tail, compare what I booted with against the last boot,
and record one continuity.receipt. Returns its payload."
  (let* ((db (kernel-db kernel)) (me (kernel-agent-id kernel))
         (previous (%latest-receipt kernel))
         (head (sql-row db "SELECT storage_sequence,event_id,integrity_hash,occurred_at FROM pai_events WHERE agent_id=?1 ORDER BY storage_sequence DESC LIMIT 1" me))
         (boot-id (format nil "b-~a" (subseq (pai-v3.kernel::sha256-hex (format nil "~a~a~a" me (now-iso8601) (random 1000000))) 0 8)))
         (diff (and previous (%fingerprint-diff (obj-get previous "fingerprint") fingerprint)))
         ;; Counted exactly, and the newest named (Beta): nothing is inferred
         ;; from a capped list, and the names are the run nearest this boot.
         (undelivered-count (or (sql-value db "SELECT count(*) FROM continuity_receipts WHERE delivered_to IS NULL LIMIT 1") 0))
         (undelivered (sql-rows db "SELECT boot_id FROM continuity_receipts WHERE delivered_to IS NULL ORDER BY event_id DESC LIMIT 50"))
         (last-delivered (let ((j (sql-value db "SELECT payload FROM continuity_receipts WHERE delivered_to>0 ORDER BY event_id DESC LIMIT 1")))
                           (and j (json-parse j))))
         (since-delivered (and undelivered last-delivered
                               (%fingerprint-diff (obj-get last-delivered "fingerprint") fingerprint))))
    (multiple-value-bind (status checked bad from) (verify-ledger-tail kernel previous)
      (declare (ignore bad))
      (let ((payload (obj "boot_id" boot-id
                          "gap_seconds" (if head (max 0 (- (now) (parse-iso8601 (fourth head)))) 0)
                          "head_seq" (if head (first head) 0) "head_event_id" (if head (second head) 0)
                          "head_hash_prefix" (if head (subseq (third head) 0 16) "")
                          "integrity_status" status "checked_rows" checked "checked_from_seq" from
                          "carried_counts" (%carried-counts kernel) "fingerprint" fingerprint
                          "deploy_status" (cond ((null previous) "first") (diff "updated") (t "unchanged")))))
        (when previous (setf (gethash "previous_boot_id" payload) (obj-get previous "boot_id")))
        (when diff (setf (gethash "deploy_diff" payload) diff))
        (when undelivered
          (setf (gethash "superseded" payload) (mapcar #'first undelivered)
                (gethash "superseded_count" payload) undelivered-count)
          (when since-delivered (setf (gethash "diff_since_delivered" payload) since-delivered))
          ;; Marked superseded, so no thought is handed an old receipt and the
          ;; record says what became of each one.
          ;; Every undelivered one, not only the named 50, so none is counted twice.
          (dolist (b (sql-rows db "SELECT boot_id FROM continuity_receipts WHERE delivered_to IS NULL ORDER BY event_id LIMIT 10000"))
            (append! kernel "continuity.receipt.delivered" (obj "boot_id" (first b) "thought_id" 0))))
        (append! kernel "continuity.receipt" payload)
        payload))))

;;; Saying it

(defun %duration-text (seconds)
  (cond ((< seconds 120) (format nil "~d seconds" seconds))
        ((< seconds 7200) (format nil "~d minutes" (round seconds 60)))
        ((< seconds 172800) (format nil "~,1f hours" (/ seconds 3600.0)))
        (t (format nil "~,1f days" (/ seconds 86400.0)))))

(defun receipt-line (payload)
  (let ((counts (obj-get payload "carried_counts")) (diff (coerce (or (obj-get payload "deploy_diff") '()) 'list)))
    (format nil "Restart receipt (~a): I was stopped and started again; the newest event before it was ~a ago. ~
My record ~a (~d rows checked against their hashes, through event ~d, ~a...). ~
~a~
Carried over: ~d open carried items, ~d open concerns, ~d thoughts in my record. ~
This is a checked record of what carried over, not a memory of the gap."
            (obj-get payload "boot_id") (%duration-text (obj-get payload "gap_seconds"))
            (let ((s (obj-get payload "integrity_status")))
              (cond ((equal s "verified") "checks out")
                    ((equal s "tail_verified") "checks out where I looked; older rows are still to check")
                    (t "has a row that does NOT match its hash: tell the operator")))
            (obj-get payload "checked_rows") (obj-get payload "head_event_id") (obj-get payload "head_hash_prefix")
            (concatenate 'string
              (cond ((equal (obj-get payload "deploy_status") "first") "This is my first recorded boot, so there is nothing to compare with. ")
                    (diff (format nil "Changed since my last boot: ~{~a~^; ~}. " diff))
                    (t "Nothing I booted with changed: same source, system, plugins and avatar. "))
              (let ((sup (coerce (or (obj-get payload "superseded") '()) 'list))
                    (since (coerce (or (obj-get payload "diff_since_delivered") '()) 'list)))
                (if sup
                    (let ((n (or (obj-get payload "superseded_count") (length sup))))
                    (format nil "This supersedes ~a (~a) whose ~a never reached a thought; ~a. "
                            (if (= n 1) "1 earlier restart" (format nil "~d earlier restarts" n))
                            (if (> n (length sup))
                                (format nil "the newest ~d: ~{~a~^, ~}" (length sup) sup)
                                (format nil "~{~a~^, ~}" sup))
                            (if (= n 1) "receipt" "receipts")
                            (if since
                                (format nil "changed since the last receipt that did: ~{~a~^; ~}" since)
                                "nothing I booted with changed across them")))
                    "")))
            (obj-get counts "carried" 0) (obj-get counts "concerns" 0) (obj-get counts "thoughts" 0))))

(defun %receipt-task-note (kernel thought)
  "The receipt line for the first thought for the operator after a restart, and
for every step of that thought; NIL otherwise."
  (when (equal "operator" (getf thought :audience))       ; a thought for the operator, not one read in their context
    (let ((row (sql-row (kernel-db kernel) "SELECT boot_id,payload,delivered_to FROM continuity_receipts ORDER BY event_id DESC LIMIT 1")))
      (when row
        (destructuring-bind (boot payload delivered) row
          (cond ((eql delivered (getf thought :id)) (receipt-line (json-parse payload)))
                ((null delivered)
                 (append! kernel "continuity.receipt.delivered" (obj "boot_id" boot "thought_id" (getf thought :id)))
                 (receipt-line (json-parse payload)))))))))

(pushnew '%receipt-task-note pai-v3.mind:*task-head-notes*)

;;; Gap-crossing arrival note (bead v3-j2u.8; the coding agent's arrival-note framing at
;;; task-head): when an operator-audience thought starts after an idle gap of at
;;; least continuity.arrival_gap_minutes (and no restart receipt is already at
;;; task-head), place gap duration, what arrived during the gap, and active open
;;; commitments carrying across the gap at the head of the task. Deterministic
;;; for a given thought-id so every step of the thought sees the same line.
;;; Explicitly a ledger check, not a lived memory of the gap.

(define-setting "continuity.arrival_gap_minutes"
  :type :integer :min 0 :max 1440 :default 60 :group "Thinking"
  :description "Minutes of silence since the last operator-audience thought before a task-head arrival note summarizes gap changes and active open commitments (0 disables).")

(defun %receipt-active-for-thought-p (kernel thought-id)
  (let ((row (sql-row (kernel-db kernel) "SELECT delivered_to FROM continuity_receipts ORDER BY event_id DESC LIMIT 1")))
    (and row (or (null (first row)) (eql (first row) thought-id)))))

(defun %arrival-commitment-line (kernel item thought-ts)
  (let* ((id (obj-get item "id"))
         (what (obj-get item "what"))
         (due (let ((v (obj-get item "due_at"))) (and (stringp v) (plusp (length v)) v)))
         (consider (let ((v (obj-get item "consider_at"))) (and (stringp v) (plusp (length v)) v)))
         (cond-text (let ((v (obj-get item "condition"))) (and (stringp v) (plusp (length v)) v)))
         (trigger (cond
                    (due (let ((delta (- (parse-iso8601 due) thought-ts)))
                           (if (<= delta 0)
                               (format nil "OVERDUE since ~a" (or (ignore-errors (local-stamp kernel due)) due))
                               (format nil "due ~a" (or (ignore-errors (local-stamp kernel due)) due)))))
                    (consider (let ((delta (- (parse-iso8601 consider) thought-ts)))
                                (if (<= delta 0)
                                    (format nil "ready to look at since ~a" (or (ignore-errors (local-stamp kernel consider)) consider))
                                    (format nil "check ~a" (or (ignore-errors (local-stamp kernel consider)) consider)))))
                    (cond-text (format nil "when: ~a" cond-text))
                    (t "open"))))
    (format nil "~a: ~a (~a)" id what trigger)))

(defun %arrival-active-commitments (kernel created-at thought-ts)
  "Up to 4 open carried items active across the gap (overdue, due/consider within
24h, or holding a condition), created at or before CREATED-AT."
  (let ((horizon (+ thought-ts 86400))
        (urgent '()) (other '()))
    (dolist (item (pai-v3.mind:carried-items kernel :state "open" :limit 16))
      (let ((made (obj-get item "created_at")))
        (when (or (not (stringp made)) (string<= made created-at))
          (let ((due (obj-get item "due_at"))
                (consider (obj-get item "consider_at"))
                (cond-text (obj-get item "condition")))
            (cond ((or (and (stringp due) (<= (parse-iso8601 due) horizon))
                       (and (stringp consider) (<= (parse-iso8601 consider) horizon)))
                   (push item urgent))
                  ((and (stringp cond-text) (plusp (length cond-text)))
                   (push item other)))))))
    (let ((picked (append (nreverse urgent) (nreverse other))))
      (subseq picked 0 (min 4 (length picked))))))

(defun arrival-task-note (kernel thought)
  "Task-head arrival note for an operator-audience thought after an idle gap.
Returns NIL when disabled, when a restart receipt is already active on THOUGHT,
when the gap is shorter than continuity.arrival_gap_minutes, or when nothing
arrived and no active commitments carry across the gap."
  (let ((gap-min (or (setting kernel "continuity.arrival_gap_minutes") 60))
        (tid (getf thought :id)))
    (when (and (plusp gap-min)
               tid
               (equal "operator" (getf thought :audience))
               (null (getf thought :parent-id))
               (not (getf thought :communicating))
               (not (%receipt-active-for-thought-p kernel tid)))
      (let* ((db (kernel-db kernel))
             (created-at (sql-value db "SELECT created_at FROM thoughts WHERE id=?1 LIMIT 1" tid))
             (prev (sql-row db "SELECT id,updated_at FROM thoughts WHERE audience=?1 AND id<?2 ORDER BY id DESC LIMIT 1"
                            "operator" tid)))
        (when (and created-at prev (second prev))
          (let* ((thought-ts (parse-iso8601 created-at))
                 (prev-ts (parse-iso8601 (second prev)))
                 (gap (- thought-ts prev-ts)))
            (when (>= gap (* 60 gap-min))
              (let* ((signals (remove-if-not
                               (lambda (s)
                                 (let ((as-of (getf s :as-of)))
                                   (and (stringp as-of) (string> as-of (second prev)) (string<= as-of created-at))))
                               (if (fboundp 'pai-v3.mind::now-visible-signals)
                                   (pai-v3.mind::now-visible-signals kernel "operator" :pass-at thought-ts :limit 16)
                                   '())))
                     (top-signals (subseq signals 0 (min 3 (length signals))))
                     (commitments (%arrival-active-commitments kernel created-at thought-ts)))
                (when (or top-signals commitments)
                  (with-output-to-string (s)
                    (format s "Arrival note (after a ~a gap since thought ~d):" (%duration-text gap) (first prev))
                    (when top-signals
                      (format s " During the gap: ~{~a~^; ~}."
                              (mapcar (lambda (sig) (format nil "[~a] ~a" (getf sig :kind) (getf sig :summary))) top-signals)))
                    (when commitments
                      (format s " Active commitments carrying across the gap: ~{~a~^; ~}."
                              (mapcar (lambda (it) (%arrival-commitment-line kernel it thought-ts)) commitments)))
                    (format s " This is a ledger check of what carried across the gap, not a memory of the time between.")))))))))))

(pushnew 'arrival-task-note pai-v3.mind:*task-head-notes*)

(defun continuity-report (kernel &optional (most 5))
  "The latest receipts, for inspect what=continuity."
  (let ((rows (sql-rows (kernel-db kernel) "SELECT payload,delivered_to FROM continuity_receipts ORDER BY event_id DESC LIMIT ?1" most)))
    (if (null rows)
        "No restart receipt yet."
        (format nil "~{~a~^~%~%~}"
                (mapcar (lambda (r) (format nil "~a~%(~a)" (receipt-line (json-parse (first r)))
                                            (cond ((null (second r)) "not given to a thought yet")
                                                  ((eql 0 (second r)) "superseded by a later restart before any thought")
                                                  (t (format nil "given to thought ~a" (second r))))))
                        rows)))))
