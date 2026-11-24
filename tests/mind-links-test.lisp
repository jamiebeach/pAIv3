(in-package #:pai-v3.test)
(use-package '#:pai-v3.mind)

;;; Links in mail, tokenized beyond the domain (operator, 2026-11-22).

(deftest a-link-is-shown-to-the-host-and-put-back-only-where-used
  (with-temp-kernel (k)
    (let* ((url "https://xodo.example/sign/abc123?token=s3cr3t&doc=9")
           (text (format nil "Please sign here: ~a. Or visit https://xodo.example for help." url))
           (shown (pai-v3.mind::tokenize-links k text)))
      (is (not (search "s3cr3t" shown)) "nothing beyond the host reaches the model")
      (is (not (search "/sign/abc123" shown)))
      (is (search "https://xodo.example/…#link-" shown) "the host stays readable")
      (is (search "Or visit https://xodo.example for help." shown) "a bare domain stays as it is")
      (is (search "…#link-" shown))
      (let* ((at (search "https://xodo.example/…" shown))
             (token-url (subseq shown at (position #\. shown :start (+ at 30)))))
        (is (equal url (pai-v3.mind::resolve-link k token-url)) "a tool gets the real address back")
        (is (equal shown (pai-v3.mind::tokenize-links k text)) "the same link always reads the same")
        (is (equal shown (pai-v3.mind::tokenize-links k shown)) "a tokenized link is not tokenized again"))
      (is (equal "https://other.example/x" (pai-v3.mind::resolve-link k "https://other.example/x")) "other addresses pass through")
      (is (equal 1 (sql-value (kernel-db k) "SELECT count(*) FROM link_tokens LIMIT 1")) "kept once"))))

(deftest a-link-in-html-mail-survives-as-text
  ;; HTML mail lost every address when tags were dropped (Xodo's signing links).
  (let ((text (html-text (pai-v3.mind::keep-anchor-links
                          "<p>Your document is ready. <a class=\"btn\" href=\"https://xodo.example/sign/abc?k=1&amp;j=2\">Review document</a></p><a name=\"x\">anchor</a>"))))
    (is (search "Review document (https://xodo.example/sign/abc?k=1&j=2)" text) "link text, then its address")
    (is (search "anchor" text) "an anchor with no address is left alone")))

(run-suite "mind-links")
