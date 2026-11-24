(in-package #:pai-v3.test)
(use-package '#:pai-v3.api)

;;; The browser tool (bead v3-0o5.4): open, look, click, type and close, as a
;;; thought calls them, against a page served here. The allow-list checks run
;;; everywhere; the rest where the image has the browser
;;; (IMAGE=pai-v3-dev:browser tools/run-tests.sh tests/api-browser-tool-test.lisp).

(defvar *bport* (+ 50000 (random 900)))
(defun b-url (&optional (path "/")) (format nil "http://127.0.0.1:~d~a" *bport* path))
(defparameter *b-operator* (obj "principal_type" "operator"))

(hunchentoot:define-easy-handler (b-form :uri "/form") ()
  (setf (hunchentoot:content-type*) "text/html")
  "<!doctype html><title>Form</title>
<label for=e>Email</label><input id=e name=email>
<label for=p>Password</label><input id=p type=password>
<a href=\"/done\">Continue</a> <a href=\"https://elsewhere.example/\">Elsewhere</a>
<div style=\"position:relative\"><button>Hidden behind</button><div style=\"position:absolute;inset:0;background:#fff\"></div></div>")
(hunchentoot:define-easy-handler (b-done :uri "/done") ()
  (setf (hunchentoot:content-type*) "text/html")
  "<!doctype html><title>Done</title><p>All done.</p><button>Again</button>")

(hunchentoot:define-easy-handler (b-redirect :uri "/away") ()
  (hunchentoot:redirect "https://elsewhere.example/" :code 302))
(hunchentoot:define-easy-handler (b-script-away :uri "/script-away") ()
  (setf (hunchentoot:content-type*) "text/html")
  "<!doctype html><title>Moving</title><script>setTimeout(() => location.href = 'https://elsewhere.example/', 200)</script><button>Stay</button>")

;;; A second site, never on the list: if the browser ever loads a page from
;;; it, the count says so.
(defvar *oport* (+ 51000 (random 900)))
(defvar *off-list-hits* 0)
(defvar *oserver* (hunchentoot:start (make-instance 'hunchentoot:easy-acceptor :port *oport* :address "127.0.0.2"
                                                                               :access-log-destination nil :message-log-destination nil)))
(hunchentoot:define-easy-handler (b-offlist :uri "/offlist" :host (format nil "127.0.0.2:~d" *oport*)) ()
  (incf *off-list-hits*)
  (setf (hunchentoot:content-type*) "text/html")
  "<!doctype html><title>Off list</title><button>Trap</button>")
(hunchentoot:define-easy-handler (b-to-offlist :uri "/to-offlist") ()
  (setf (hunchentoot:content-type*) "text/html")
  (format nil "<!doctype html><title>Links</title><a href=\"http://127.0.0.2:~d/offlist\">Off list</a>" *oport*))
(hunchentoot:define-easy-handler (b-frame-offlist :uri "/frame-offlist") ()
  (setf (hunchentoot:content-type*) "text/html")
  (format nil "<!doctype html><title>Framed</title><iframe src=\"http://127.0.0.2:~d/offlist\"></iframe><button>Here</button>" *oport*))
(hunchentoot:define-easy-handler (b-popup-offlist :uri "/popup-offlist") ()
  (setf (hunchentoot:content-type*) "text/html")
  (format nil "<!doctype html><title>Popup</title><a target=\"_blank\" href=\"http://127.0.0.2:~d/offlist\">New window</a>" *oport*))
(hunchentoot:define-easy-handler (b-two-offlist :uri "/two-offlist") ()
  (setf (hunchentoot:content-type*) "text/html")
  (format nil "<!doctype html><title>Two</title><iframe src=\"http://127.0.0.2:~d/offlist\"></iframe><iframe src=\"http://127.0.0.3:~d/offlist\"></iframe>" *oport* *oport*))
(hunchentoot:define-easy-handler (b-redirect-offlist :uri "/redirect-offlist") ()
  (hunchentoot:redirect (format nil "http://127.0.0.2:~d/offlist" *oport*) :code 302))

(defvar *bserver* (hunchentoot:start (make-instance 'hunchentoot:easy-acceptor :port *bport* :address "127.0.0.1"
                                                                               :access-log-destination nil :message-log-destination nil)))

(defun %b (k &rest args) (run-browser-tool k (apply #'obj args)))
(defun %ref (look name)
  "The ref of the line in LOOK naming NAME."
  (let* ((at (search (format nil "\"~a\"" name) look))
         (open (and at (position #\[ look :end at :from-end t))))
    (and open (parse-integer look :start (1+ open) :junk-allowed t))))

(deftest the-browser-opens-only-the-sites-it-may
  (with-temp-kernel (k)
    (is (search "not on the sites my browser may open" (browser-may-open k "https://example.com/")) "nothing is allowed by default")
    (is (search "only http and https" (browser-may-open k "data:text/html,hi")))
    (is (search "only http and https" (browser-may-open k "file:///etc/passwd")))
    (change-setting k "browser.allowed_origins" (list "https://example.com" ".docs.example.org") :origin *b-operator*)
    (is (null (browser-may-open k "https://example.com/a?b=c")) "an origin on the list")
    (is (browser-may-open k "http://example.com/") "a different scheme is a different origin")
    (is (browser-may-open k "https://example.com:8443/") "and so is a different port")
    (is (null (browser-may-open k "https://docs.example.org/x")) "a dotted host allows itself")
    (is (null (browser-may-open k "https://api.docs.example.org/x")) "and its subdomains")
    (is (browser-may-open k "https://evildocs.example.org/") "but not a host that merely ends the same")
    (is (browser-may-open k "https://example.com@evil.example/") "userinfo does not fool it")
    (change-setting k "browser.allowed_origins" (list "http://plain.example") :origin *b-operator*)
    (is (null (browser-may-open k "https://plain.example/page")) "a listed http site may be reached on https, as the browser upgrades")
    (is (browser-may-open k "http://other.example/") "but no other site")
    (is (search "its own error page" (browser-may-open k "chrome-error://chromewebdata/")) "a failed load says so, not 'only http'")))

(deftest the-browser-tool-reads-acts-and-refuses
  (if (not (browser-available-p))
      (is t "no browser in this image: skipped")
      (with-temp-kernel (k)
        (change-setting k "browser.allowed_origins" (list (format nil "http://127.0.0.1:~d" *bport*)) :origin *b-operator*)
        (let ((look (%b k "action" "open" "url" (b-url "/form"))))
          (is (search "Page: Form" look) "open goes there and looks")
          (is (search "a sensitive field" look))
          (let ((email (%ref look "Email")) (pw (search "a sensitive field" look)))
            (is (search "Sent." (%b k "action" "type" "ref" email "text" "hello")) "typing into an ordinary field")
            (is (equal "hello" (pai-v3.api::%page-eval (gethash (kernel-agent-id k) pai-v3.api::*browsers*)
                                                       "document.getElementById('e').value"))
                "the text is in the field")
            (let* ((look2 (%b k "action" "look"))
                   (pw-ref (parse-integer look2 :start (1+ (position #\[ look2 :end (search "a sensitive field" look2) :from-end t)) :junk-allowed t)))
              (declare (ignore pw))
              (is (search "sensitive" (%b k "action" "type" "ref" pw-ref "text" "hunter2")) "a sensitive field is refused")
              (is (equal "" (pai-v3.api::%page-eval (gethash (kernel-agent-id k) pai-v3.api::*browsers*)
                                                    "document.getElementById('p').value"))
                  "and nothing reached it")
              (is (search "covered" (%b k "action" "click" "ref" (%ref look2 "Hidden behind"))) "a covered button is refused")
              (is (search "no such ref" (%b k "action" "click" "ref" 999)) "a ref not in the last look")
              (let ((after (%b k "action" "click" "ref" (%ref look2 "Continue"))))
                (is (search "Page: Done" after) "a click follows a link, and the look after shows where")
                (is (search "nothing more" after) "and says it shows only what changed"))
              (is (search "no such ref" (%b k "action" "click" "ref" email)) "a ref from an older look is refused, not retargeted"))))
        (%b k "action" "open" "url" (b-url "/form"))
        (let ((look (%b k "action" "look")))
          (is (search "not on my list" (%b k "action" "click" "ref" (%ref look "Elsewhere")))
              "a link off the list is left at once"))
        (is (search "not on the sites" (%b k "action" "open" "url" "https://elsewhere.example/")) "open refuses off the list")
        (setf *off-list-hits* 0)
        (let ((look (%b k "action" "open" "url" (b-url "/to-offlist"))))
          (is (search "stopped before loading" (%b k "action" "click" "ref" (%ref look "Off list")))
              "a click to a site off the list is stopped before the page loads"))
        (is (search "stopped before loading" (%b k "action" "open" "url" (b-url "/redirect-offlist")))
            "and so is a redirect")
        (let ((r (%b k "action" "open" "url" (b-url "/two-offlist"))))
          (is (and (search "127.0.0.2" r) (search "127.0.0.3" r)) "every site reached for is named, not only the last"))
        (%b k "action" "open" "url" (b-url "/frame-offlist"))
        (sleep 1)
        (let ((look (%b k "action" "open" "url" (b-url "/popup-offlist"))))
          (%b k "action" "click" "ref" (%ref look "New window"))
          (sleep 1))
        (is (= 0 *off-list-hits*) "the site off the list was never asked for a page, not by a frame or a popup either")
        ;; Offline here, the redirect's target does not resolve: either way nothing off the list is offered.
        (let ((r (%b k "action" "open" "url" (b-url "/away"))))
          (is (or (search "not on my list" r) (search "did not load" r))
              "a redirect off the list offers nothing there")
          (is (not (search "[" r)) "no element of it is listed"))
        ;; The script moves the page 200 ms in: open (which settles half a
        ;; second) or the look after reports it, whichever saw it happen.
        (let* ((opened (%b k "action" "open" "url" (b-url "/script-away")))
               (looked (progn (sleep 1.5) (%b k "action" "look")))
               (both (concatenate 'string opened looked)))
          (is (or (search "moved to a site not on my list" both) (search "stopped before loading" both)
                  (search "not on my list" both))
              (format nil "a script that moves the page later is reported; got ~a" (subseq both 0 (min 300 (length both))))))
        (is (search "Closed" (%b k "action" "close")))
        (is (search "not open" (%b k "action" "look")) "after close there is nothing to look at"))))

(run-suite "api-browser-tool")
