(in-package #:pai-v3.test)
(use-package '#:pai-v3.api)

;;; The agent's browser (bead v3-0o5.4), against a real Chromium through the
;;; pai-browser helper. Runs where the image has the helper
;;; (IMAGE=pai-v3-dev:browser tools/run-tests.sh tests/api-browser-test.lisp);
;;; elsewhere it says so and checks nothing.

(defparameter *bt-page*
  (concatenate 'string "data:text/html,"
               "<title>Test page</title><label for=e>Email</label><input id=e name=email>"
               "<label for=p>Password</label><input id=p type=password><button data-testid=go>Sign in</button>"))

(deftest the-browser-reads-a-page-and-closes-with-its-reason
  (if (not (browser-available-p))
      (is t "no browser in this image: skipped")
      (with-temp-kernel (k)
        (let ((b (start-browser k)))
          (is (browser-alive-p b) "it starts through the helper")
          (is (search "Chrome" (obj-get (cdp-call b "Browser.getVersion") "product")) "and answers over the pipe")
          (is (eq b (start-browser k)) "one browser per agent")
          (let* ((s (browser-navigate b *bt-page*))
                 (text (render-page-targets s)))
            (is (search "Page: Test page" text) "a page is read through the in-page script")
            (is (search "button \"Sign in\"" text))
            (is (search "a sensitive field" text) "the password field is sensitive"))
          (is (equal "1002" (string-trim '(#\Space #\Newline)
                                         (uiop:run-program
                                          (list "sh" "-c" "for d in /proc/[0-9]*; do grep -qa 'lib/chromium/chromium' $d/cmdline 2>/dev/null && { stat -c %u $d; break; }; done")
                                          :output :string :ignore-error-status t)))
              "it runs as the browser user")
          (is (null (sweep-browser k)) "not idle yet")
          (change-setting k "browser.idle_minutes" 1 :origin (obj "principal_type" "operator"))
          (setf (pai-v3.api::browser-last-activity b) (- (get-universal-time) 120))
          (is (equal "idle" (sweep-browser k)) "idle past the setting closes it")
          (is (not (browser-alive-p b)))
          (is (equal "idle" (sql-value (kernel-db k) "SELECT json_extract(event_json,'$.payload.reason') FROM pai_events WHERE event_type='browser.closed' ORDER BY storage_sequence DESC LIMIT 1"))
              "and the reason is recorded")
          (let* ((b1 (start-browser k)) (t0 (get-internal-real-time)))
            (is (browser-mark-activity k) "operator activity can be counted")
            (close-browser k "explicit")
            (is (< (- (get-internal-real-time) t0) (* 3 internal-time-units-per-second))
                "a close is a clean shutdown, not a five-second wait for a kill")
            (is (not (browser-alive-p b1))))
          ;; The agent process restarting while its browser runs: the table is
          ;; empty, the ledger says started, the next start records what became of it.
          (start-browser k)
          (clrhash pai-v3.api::*browsers*)
          (let ((b3 (start-browser k)))
            (is (browser-alive-p b3) "a new browser starts over an orphaned one")
            (is (equal "found on start: the agent restarted while it ran"
                       (sql-value (kernel-db k) "SELECT json_extract(event_json,'$.payload.detail') FROM pai_events WHERE event_type='browser.closed' ORDER BY storage_sequence DESC LIMIT 1"))
                "and the orphaned session is recorded as gone")
            (close-browser k "explicit"))
          (let ((b4 (start-browser k)))
            (setf (pai-v3.api::browser-reader-end b4) "unreadable: invalid UTF-8")
            (is (not (browser-alive-p b4)) "a dead reader is a dead browser, though the process runs")
            (is (equal "browser unreadable" (sweep-browser k)) "and is recorded as its own fact"))
          (let ((b5 (start-browser k)))
            (setf (pai-v3.api::browser-reader-end b5) "eof")
            (is (equal "pipe ended" (sweep-browser k)) "a pipe that ended with the process alive is its own fact, not idle"))
          (let ((b2 (start-browser k)))
            (is (not (eq b b2)) "a new session after an end")
            (pai-v3.api::stop-browser-processes)          ; as a crash: the agent cannot signal 1002 itself
            (loop repeat 50 while (sb-ext:process-alive-p (pai-v3.api::browser-process b2)) do (sleep 0.1))
            (let ((r (sweep-browser k)))
              (is (member r '("browser gone" "browser unreadable") :test #'equal) "a crash is told apart from a close")
              (is (member (sql-value (kernel-db k) "SELECT json_extract(event_json,'$.payload.reason') FROM pai_events WHERE event_type='browser.closed' ORDER BY storage_sequence DESC LIMIT 1")
                          '("browser gone" "browser unreadable") :test #'equal)
                  "and recorded")))))))

(run-suite "api-browser")
