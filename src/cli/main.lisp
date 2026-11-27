(defpackage #:pai-v3.cli
  (:use #:cl #:pai-v3.kernel #:pai-v3.trust #:pai-v3.host)
  (:export #:main #:run-command))
(in-package #:pai-v3.cli)

;;; The pai command (spec §17; NFR PORT-1, ENC-8). One executable per OS;
;;; no container needed.
;;;
;;;   pai init <dir> <agent-id> [--passphrase] [--keyfile PATH] [--no-keychain]
;;;   pai run <dir>
;;;   pai backup-init <dir> <backup-dir> [--passphrase] [--keyfile PATH] [--no-keychain]
;;;   pai backup <dir>
;;;   pai restore <backup-dir> <stamp> <target-dir> [--passphrase] [--keyfile PATH] [--no-keychain]
;;;   pai backups <backup-dir>
;;;   pai secret-set <dir> <name> <host>[,<host>...]     (value read from stdin)
;;;   pai pair <dir>                                     (a one-use code to enrol a first device)
;;;   pai unlock-methods <dir>
;;;   pai settings <dir>                       list every setting
;;;   pai settings-export <dir>                print them as JSON
;;;   pai settings-import <dir> <file> [--apply]  show the changes; apply with --apply
;;;
;;; The command does lifecycle only. Configuration is settings in the store
;;; (changed from the phone, by file import, or by the agent within bounds),
;;; never flags. Secrets, passphrases and recovery codes are read from
;;; standard input, never from arguments or the environment.

(defparameter +console-origin+
  (obj "principal_type" "operator" "principal_id" "operator" "auth_method" "host-console")
  "Someone at the host with the agent's keys is the operator.")

(defun %say (fmt &rest args) (apply #'format t fmt args) (terpri) (finish-output))

(defun %ask (prompt)
  (format *error-output* "~a: " prompt) (finish-output *error-output*)
  (let ((line (read-line *standard-input* nil "")))
    (string-trim '(#\Return #\Newline #\Space) line)))

(defun %flag (args name) (member name args :test #'string=))
(defun %option (args name) (second (member name args :test #'string=)))
(defun %positional (args)
  (loop with skip = nil
        for a in args
        if skip do (setf skip nil)
        else if (member a '("--keyfile") :test #'string=) do (setf skip t)
        else unless (and (> (length a) 2) (string= "--" a :end2 2)) collect a))

(defun %methods (args)
  (append (unless (%flag args "--no-keychain") '("keychain"))
          (when (%flag args "--passphrase") '("passphrase"))
          (when (%option args "--keyfile") '("keyfile"))))

(defun %show-recovery (what code)
  (%say "")
  (%say "~a recovery code (shown once; keep it offline, away from this machine):" what)
  (%say "")
  (%say "    ~a" code)
  (%say ""))

(defun cmd-init (args)
  (destructuring-bind (dir agent-id &rest ignore) (%positional args)
    (declare (ignore ignore))
    (let ((code (init-agent dir agent-id :methods (%methods args)
                                         :passphrase (and (%flag args "--passphrase") (%ask "Passphrase"))
                                         :keyfile (%option args "--keyfile"))))
      (%say "Created agent ~a in ~a." agent-id dir)
      (%show-recovery "Storage" code))))

(defun %open (dir)
  "Open DIR, asking for a passphrase or recovery code only if no unattended
method works."
  (handler-case (open-agent dir)
    (keyring-error ()
      (let ((answer (%ask "Passphrase or recovery code")))
        (if (find #\- answer)
            (open-agent dir :recovery-code answer)
            (open-agent dir :passphrase answer))))))

(defvar *dump-lock* (bt:make-lock "thread dump"))
(defvar *dump-kernel* nil "The running agent's kernel, so a dump can name who holds its lock.")

(defun dump-threads (&rest ignore)
  "Print every thread's backtrace to standard error: what each is doing,
for when the agent stops answering. Sent with SIGUSR1; nothing stops."
  (declare (ignore ignore))
  (format *error-output* "~&=== thread dump at ~a: ~d threads~%" (now-iso8601) (length (sb-thread:list-all-threads)))
  ;; Who holds the kernel lock, by thread name: a stack stops at the first
  ;; foreign frame, so the holder of a stuck lock could not be seen
  ;; (Specter, 2026-11-27: 65 threads waited on locks behind an unnamed holder).
  (let ((owner (ignore-errors (sb-thread:mutex-owner (pai-v3.kernel::kernel-lock *dump-kernel*)))))
    (format *error-output* "kernel lock held by: ~a~%" (if owner (sb-thread:thread-name owner) "nobody")))
  (dolist (thread (sb-thread:list-all-threads))
    (flet ((dump ()
             (bt:with-lock-held (*dump-lock*)
               (format *error-output* "~&--- ~a~%" (sb-thread:thread-name thread))
               (pai-v3.kernel::print-safe-backtrace *error-output* :count 60)
               (finish-output *error-output*))))
      (if (eq thread sb-thread:*current-thread*)
          (dump)
          (ignore-errors (sb-thread:interrupt-thread thread #'dump))))))

(defun cmd-run (args)
  (destructuring-bind (dir &rest ignore) (%positional args)
    (declare (ignore ignore))
    ;; Plugins load first, so the projections and tools they define are there
    ;; when the agent opens (plugins.lisp). None found is fine.
    (pai-v3.api:load-plugins)
    (let* ((config (agent-config dir))
           (handle (%open dir)))
      ;; Before anything else is written: what carried over, checked (v3-snn).
      (setf *dump-kernel* (agent-handle-kernel handle))
      (handler-case (pai-v3.api:record-boot-receipt (agent-handle-kernel handle))
        (error (e) (%say "WARNING: the restart receipt could not be made: ~a" e)))
      (let ((agent (pai-v3.api:start-agent
                    (agent-handle-kernel handle)
                    :port (obj-get config "port" 8080)
                    :address (coerce (obj-get config "address" "127.0.0.1") 'simple-string)
                    ;; Passkeys need a name, not an address: a local agent is localhost.
                    :rp-id (obj-get config "rp_id" "localhost")
                    :origin (obj-get config "origin" (format nil "http://localhost:~a" (obj-get config "port" 8080)))
                    ;; Other names it answers at, such as a Tailscale address for a phone.
                    :sites (loop for site in (obj-get config "sites")
                                 collect (cons (obj-get site "rp_id") (obj-get site "origin")))
                    :on-idle (lambda () (maybe-backup handle)))))
        (%say "~a is running on ~a:~a." (obj-get config "agent_id")
              (obj-get config "address" "127.0.0.1") (pai-v3.api:agent-port agent))
        (let ((warning (not-ready-warning (agent-handle-kernel handle))))
          (when warning (%say "WARNING: ~a" warning)))
        ;; kill -USR1 (docker kill -s USR1) prints what every thread is doing.
        (sb-sys:enable-interrupt sb-unix:sigusr1 #'dump-threads)
        (handler-case (loop (sleep 3600))
          (sb-sys:interactive-interrupt ()
            (pai-v3.api:stop-agent agent)
            (close-agent handle)
            (%say "Stopped.")))))))

(defun cmd-backup-init (args)
  (destructuring-bind (dir backup-dir &rest ignore) (%positional args)
    (declare (ignore ignore))
    (let* ((config (agent-config dir))
           (code (init-backups backup-dir (obj-get config "agent_id")
                               :methods (%methods args)
                               :passphrase (and (%flag args "--passphrase") (%ask "Backup passphrase"))
                               :keyfile (%option args "--keyfile")))
           (handle (%open dir)))
      (unwind-protect
           (change-setting (agent-handle-kernel handle) "backup.dir" (namestring backup-dir)
                           :origin +console-origin+ :reason "backups set up from the host")
        (close-agent handle))
      (%say "Backups for ~a will go to ~a, daily." (obj-get config "agent_id") backup-dir)
      (%show-recovery "Backup" code))))

(defun cmd-backup (args)
  (destructuring-bind (dir &rest ignore) (%positional args)
    (declare (ignore ignore))
    (let* ((handle (%open dir)) (backup-dir (setting (agent-handle-kernel handle) "backup.dir")))
      (unwind-protect (%say "Backed up as ~a." (backup-agent handle backup-dir))
        (close-agent handle)))))

(defun cmd-restore (args)
  (destructuring-bind (backup-dir stamp target &rest ignore) (%positional args)
    (declare (ignore ignore))
    (let* ((unlock (list :methods (%methods args)
                         :passphrase (and (%flag args "--passphrase") (%ask "Passphrase"))
                         :keyfile (%option args "--keyfile")))
           (code (handler-case (apply #'restore-agent backup-dir stamp target unlock)
                   (keyring-error ()
                     (apply #'restore-agent backup-dir stamp target
                            :backup-recovery-code (%ask "Backup recovery code") unlock)))))
      (%say "Restored ~a into ~a." stamp target)
      (%show-recovery "New storage" code))))

(defun cmd-backups (args)
  (dolist (stamp (list-backups (first (%positional args)))) (%say "~a" stamp)))

(defun cmd-pair (args)
  "pai pair <dir>: a one-use code to enrol a device's passkey, for ten minutes."
  (destructuring-bind (dir &rest ignore) (%positional args)
    (declare (ignore ignore))
    (%with-agent dir (lambda (k)
                       (%say "Pairing code: ~a" (issue-console-pairing-code k))
                       (%say "Open the agent's address, choose \"Use a recovery code\", enter it and create a passkey. It works once, for ten minutes.")))))

(defun cmd-secret-set (args)
  (destructuring-bind (dir name hosts &rest ignore) (%positional args)
    (declare (ignore ignore))
    (let ((handle (%open dir)))
      (unwind-protect
           (let ((hosts (loop for h in (uiop:split-string hosts :separator ",")
                              when (plusp (length h)) collect h)))
             (set-secret name (%ask (format nil "Value for ~a" name)) hosts)
             (append! (agent-handle-kernel handle) "secret.set"
                      (obj "name" name "hosts" hosts "origin" +console-origin+))
             (%say "Stored ~a for ~{~a~^, ~}." name hosts))
        (close-agent handle)))))

(defun cmd-unlock-methods (args)
  (loop for (id method) in (unlock-methods (first (%positional args)))
        do (%say "~a  ~a" method id)))

(defun %with-agent (dir fn)
  (let ((handle (%open dir)))
    (unwind-protect (funcall fn (agent-handle-kernel handle)) (close-agent handle))))

(defun cmd-settings (args)
  (%with-agent (first (%positional args))
               (lambda (k)
                 (dolist (s (settings-list k))
                   (%say "~a~:[~; (changed)~]  ~a  = ~a" (obj-get s "name") (eq t (obj-get s "changed"))
                         (obj-get s "group") (json-encode (obj-get s "value")))))))

(defun cmd-settings-export (args)
  (%with-agent (first (%positional args)) (lambda (k) (%say "~a" (json-encode (export-settings k))))))

(defun cmd-settings-import (args)
  (destructuring-bind (dir file &rest ignore) (%positional args)
    (declare (ignore ignore))
    (%with-agent dir
                 (lambda (k)
                   (let* ((values (json-parse (uiop:read-file-string file)))
                          (changes (import-settings k values :origin +console-origin+
                                                             :dry-run (not (%flag args "--apply")))))
                     (if (null changes)
                         (%say "Nothing to change.")
                         (dolist (c changes)
                           (%say "~a: ~a -> ~a" (first c) (json-encode (second c)) (json-encode (third c)))))
                     (when (and changes (not (%flag args "--apply")))
                       (%say "Not applied. Run again with --apply to apply these changes.")))))))

(defun cmd-persona-set (args)
  "Set the persona from a JSON file with persona_id, identity, voice and
optionally instructions and tone."
  (destructuring-bind (dir file &rest ignore) (%positional args)
    (declare (ignore ignore))
    (%with-agent dir
                 (lambda (k)
                   (let ((p (json-parse (uiop:read-file-string file))))
                     (flet ((need (key) (or (obj-get p key) (error "~a has no ~s" file key))))
                       (append! k "persona.profile.set"
                                (obj "persona_id" (need "persona_id") "revision" (obj-get p "revision" 1)
                                     "identity" (need "identity") "voice" (need "voice")))
                       (when (obj-get p "instructions")
                         (append! k "persona.instructions.set"
                                  (obj "revision" (obj-get p "revision" 1) "text" (obj-get p "instructions"))))
                       (when (obj-get p "tone")
                         (append! k "persona.tone.set" (obj "text" (obj-get p "tone"))))
                       (%say "Persona ~a set." (need "persona_id"))))))))

(defun cmd-graph-reset (args)
  "Start the agent's graph again; the ledger keeps what was there and the reason."
  (destructuring-bind (dir &rest reason) (%positional args)
    (when (null reason) (error "Give the reason for the reset."))
    (%with-agent dir (lambda (k) (pai-v3.mind::reset-graph k (format nil "~{~a~^ ~}" reason))
                       (%say "Graph reset. Health: ~a" (json-encode (pai-v3.mind:graph-health k)))))))

(defun cmd-graph-polarity (args)
  "With no fact ids, list live negative facts; with FACT-ID... and a reason
after --, set each to positive."
  (destructuring-bind (dir &rest rest) (%positional args)
    (let* ((cut (position "--" rest :test #'equal))
           (ids (if cut (subseq rest 0 cut) rest))
           (reason (if cut (format nil "~{~a~^ ~}" (subseq rest (1+ cut))) "")))
      (%with-agent dir
                   (lambda (k)
                     (if (null ids)
                         (dolist (r (sql-rows (kernel-db k) "SELECT id,text FROM graph_facts WHERE status=?1 AND polarity=?2 ORDER BY id LIMIT 200" "active" "negative"))
                           (%say "~a  ~a" (first r) (second r)))
                         (progn
                           (when (zerop (length reason)) (error "Give the reason after --."))
                           (dolist (id ids)
                             (%say "~a -> ~a" id (pai-v3.mind::correct-polarity k id "positive" reason))))))))))

(defun cmd-graph-recover (args)
  "Recover unconnected entities from an export of the messages that mention them."
  (destructuring-bind (dir file source earlier &optional (limit "200")) (%positional args)
    (%with-agent dir
                 (lambda (k)
                   (%say "~a" (json-encode (pai-v3.mind::recover-orphans
                                            k (json-parse (uiop:read-file-string file :external-format :utf-8))
                                            :limit (parse-integer limit) :source-agent source :earlier-agent earlier)))))))

(defun cmd-graph-import (args)
  "Import a v2 graph export into the agent's graph, with lineage."
  (destructuring-bind (dir file source earlier &optional (generation "v1")) (%positional args)
    (%with-agent dir
                 (lambda (k)
                   (let ((result (pai-v3.mind::import-graph k (json-parse (uiop:read-file-string file :external-format :utf-8))
                                                            :source-agent source :earlier-agent earlier
                                                            :earlier-generation generation)))
                     (%say "~a" (json-encode result))
                     (%say "Health after import: ~a" (json-encode (pai-v3.mind:graph-health k))))))))

(defparameter +commands+
  '(("init" . cmd-init) ("run" . cmd-run) ("backup-init" . cmd-backup-init) ("backup" . cmd-backup)
    ("restore" . cmd-restore) ("backups" . cmd-backups) ("secret-set" . cmd-secret-set) ("pair" . cmd-pair)
    ("unlock-methods" . cmd-unlock-methods) ("settings" . cmd-settings)
    ("settings-export" . cmd-settings-export) ("settings-import" . cmd-settings-import)
    ("persona-set" . cmd-persona-set) ("graph-import" . cmd-graph-import)
    ("graph-reset" . cmd-graph-reset) ("graph-polarity" . cmd-graph-polarity) ("graph-recover" . cmd-graph-recover)))

(defun run-command (argv)
  "Run one command. Returns the process exit code."
  (let ((command (cdr (assoc (first argv) +commands+ :test #'string=))))
    (if (null command)
        (progn (%say "Usage: pai <command> ...  Commands: ~{~a~^, ~}." (mapcar #'car +commands+)) 2)
        (handler-case (progn (funcall command (rest argv)) 0)
          ;; Output cut off by the reader (pai settings | head): not an error.
          (sb-int:broken-pipe () 0)
          ((or keyring-error store-locked agent-locked setting-refused) (e) (%say "~a" e) 1)
          (error (e) (%say "Failed: ~a" e) 1)))))

(defun main ()
  "Entry point of the executable. Foreign libraries are found afresh on the
machine it runs on."
  (pai-v3.kernel::reload-sqlite-library)
  (ignore-errors (cl+ssl:reload))
  (sb-ext:exit :code (handler-case (run-command (rest sb-ext:*posix-argv*))
                       (sb-int:broken-pipe () 0))
              :abort t))
