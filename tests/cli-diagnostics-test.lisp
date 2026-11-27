(in-package #:pai-v3.test)

(deftest connection-printing-hides-credentials
  (let ((connection (pai-v3.kernel::%make-db nil "synthetic-private-path")))
    (setf (pai-v3.kernel::db-key connection) "SYNTHETIC-KEY-MUST-NOT-PRINT")
    (let ((text (prin1-to-string (list connection))))
      (is (search "DB" text))
      (is (not (search "SYNTHETIC-KEY" text)))
      (is (not (search "synthetic-private-path" text))))))

(declaim (notinline diagnostic-credential-frame))
(defun diagnostic-credential-frame (credential)
  (declare (optimize (debug 3) (speed 0)))
  (prog1 (with-output-to-string (out)
           (pai-v3.kernel::print-safe-backtrace out :count 40))
    (assert (stringp credential))))

(deftest backtraces-keep-functions-without-arguments
  (let ((text (diagnostic-credential-frame "SYNTHETIC-TOKEN-MUST-NOT-PRINT")))
    (is (search "DIAGNOSTIC-CREDENTIAL-FRAME" text))
    (is (not (search "SYNTHETIC-TOKEN" text)))
    (is (not (search "remaining frames unavailable" text)))))
(deftest a-thread-dump-names-who-holds-the-kernel-lock
  ;; Specter, 2026-11-27: 65 threads waited behind a lock holder whose stack
  ;; stopped at a foreign frame, so nobody could see who it was.
  (with-temp-kernel (k)
    (let ((pai-v3.cli::*dump-kernel* k) (held nil) (release nil))
      (let ((holder (bt:make-thread (lambda ()
                                      (bt:with-recursive-lock-held ((pai-v3.kernel::kernel-lock k))
                                        (setf held t)
                                        (loop until release do (sleep 0.01))))
                                    :name "synthetic-lock-holder")))
        (loop until held do (sleep 0.01))
        (let ((text (with-output-to-string (*error-output*) (pai-v3.cli::dump-threads))))
          (is (search "kernel lock held by: synthetic-lock-holder" text) text))
        (setf release t)
        (bt:join-thread holder))
      (let ((text (with-output-to-string (*error-output*) (pai-v3.cli::dump-threads))))
        (is (search "kernel lock held by: nobody" text))))))

(run-suite "cli-diagnostics")
