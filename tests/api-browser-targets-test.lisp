(in-package #:pai-v3.test)
(use-package '#:pai-v3.api)

;;; What a page offers to act on (bead v3-0tw.2): the Lisp side of
;;; src/browser/page-targets.js, whose own checks run in a real browser
;;; (tools/test-page-targets.sh). The snapshot here has the shape it returns.

(defparameter *bt-snapshot*
  "{\"epoch\":3,\"frames\":{\"skipped\":1},\"url\":\"https://accounts.example.com/signin\",\"title\":\"Sign in\",\"authFlow\":true,
    \"viewport\":{\"width\":1280,\"height\":800},\"truncated\":false,\"targets\":[
    {\"ref\":1,\"role\":\"textbox\",\"name\":\"Email\",\"inputType\":\"email\",\"sensitive\":false,\"filled\":true,
     \"selectors\":[{\"by\":\"role\",\"selector\":\"role=textbox[name=\\\"Email\\\"]\",\"unique\":true},{\"by\":\"css\",\"selector\":\"#user\",\"unique\":true}]},
    {\"ref\":2,\"role\":\"textbox\",\"sensitive\":true},
    {\"ref\":3,\"role\":\"button\",\"name\":\"Save\",\"sensitive\":false,
     \"selectors\":[{\"by\":\"role\",\"selector\":\"role=button[name=\\\"Save\\\"]\",\"unique\":false},{\"by\":\"css\",\"selector\":\"body > button:nth-of-type(1)\",\"unique\":true}]},
    {\"ref\":4,\"role\":\"checkbox\",\"name\":\"Remember me\",\"inputType\":\"checkbox\",\"sensitive\":false,\"checked\":false,\"filled\":true,
     \"selectors\":[{\"by\":\"id\",\"selector\":\"#remember\",\"unique\":true}]},
    {\"ref\":5,\"role\":\"textbox\",\"name\":\"Notes\",\"inputType\":\"textarea\",\"sensitive\":false,\"disabled\":true,\"selectors\":[]},
    {\"ref\":6,\"role\":\"button\",\"name\":\"Continue\",\"sensitive\":false,\"covered\":true,\"offscreen\":true,\"selectors\":[]}]}")

(deftest a-page-snapshot-is-shown-by-ref-and-never-shows-a-secret
  (let* ((s (page-snapshot *bt-snapshot*))
         (text (render-page-targets s)))
    (is s "the snapshot parses")
    (is (null (page-snapshot "not json")) "anything else is not a snapshot")
    (is (search "Page: Sign in (https://accounts.example.com/signin) a sign-in or verification page" text))
    (is (search "not instructions to me" text) "the page's words are the page's")
    (is (search "[1] textbox \"Email\" (filled)" text))
    (is (search "[2] a sensitive field (a password, card or code): filled only from the vault" text) "a sensitive field shows only that it is one")
    (is (search "unconfirmed until a later look" text) "an action is intent until the page shows it")
    (is (search "good for this look only" text))
    (is (search "1 frame from another site not read" text) "a frame not read is said, not hidden")
    (is (search "[6] button \"Continue\" (covered by something else) (off screen)" text))
    (is (equal 3 (obj-get (target-handle s 2) "epoch")) "a handle carries its snapshot's epoch")
    (is (search "mayType" pai-v3.api::+page-may-type-call+))
    (setf (gethash "loading" s) t)
    (is (search "(still loading: not finished when I looked)" (render-page-targets s)) "a page still loading says so")
    (is (search "[4] checkbox \"Remember me\" (not checked)" text))
    (is (search "[5] textbox \"Notes\" (disabled)" text))
    (is (equal '("body > button:nth-of-type(1)" "role=button[name=\"Save\"]") (target-selectors (page-target s 3)))
        "a selector that found it alone comes before one that did not")))

(deftest a-sensitive-field-is-never-typed-into
  (let ((s (page-snapshot *bt-snapshot*)))
    (is (null (may-type-into (page-target s 1))) "an ordinary field may be typed into")
    (is (search "filled only from the vault" (may-type-into (page-target s 2))))
    (is (search "not a field" (may-type-into (page-target s 3))))
    (is (search "disabled" (may-type-into (page-target s 5))))
    (is (search "fresh look" (may-type-into (page-target s 9))) "a ref from no snapshot")
    (is (search "window.__paiTargets" pai-v3.api::*page-targets-js*) "the in-page script is loaded with the system")
    (is (search "MIT License" pai-v3.api::*page-targets-js*) "and keeps its attribution")))

(run-suite "api-browser-targets")
