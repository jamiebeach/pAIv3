(in-package #:pai-v3.test)
(use-package '#:pai-v3.api)

;;; Reading a PDF attached to mail (bead v3-2nw). The PDF is made here by the
;;; image's own Chromium printing a page, so the test needs both pdftotext and
;;; Chromium (IMAGE=pai-v3-dev:browser); elsewhere it says so and checks the rest.

(defun %make-pdf (html)
  "OCTETS of a PDF of HTML, printed by Chromium, or NIL when there is none here."
  (let ((in (format nil "/tmp/pdf-src-~36r.html" (random (expt 36 8))))
        (out (format nil "/tmp/pdf-out-~36r.pdf" (random (expt 36 8)))))
    (when (probe-file "/usr/lib/chromium/chromium")
      (with-open-file (s in :direction :output :if-exists :supersede) (write-string html s))
      (uiop:run-program (list "/usr/lib/chromium/chromium" "--headless=new" "--no-sandbox" "--disable-gpu"
                              (format nil "--print-to-pdf=~a" out) "--no-pdf-header-footer" (format nil "file://~a" in))
                        :ignore-error-status t :output nil :error-output nil)
      (when (probe-file out)
        (with-open-file (s out :element-type '(unsigned-byte 8))
          (let ((v (make-array (file-length s) :element-type '(unsigned-byte 8)))) (read-sequence v s) v))))))

(deftest a-pdf-is-told-apart-from-a-picture
  (is (pdf-type-p "application/pdf" "x.bin"))
  (is (pdf-type-p "application/octet-stream" "Saunacore Stove Manual 2021.PDF") "by its name when the type is generic")
  (is (not (pdf-type-p "image/png" "photo.png"))))

(deftest a-pdf-attachment-is-read-as-text
  (let ((pdf (and (probe-file pai-v3.api::*pdf-reader*)
                  (%make-pdf "<html><body><h1>Invoice 2608</h1><p>SaunaCore stove, 8 kW, quantity 1.</p><p>Total: $2,450.00</p></body></html>"))))
    (if (null pdf)
        (is t "no pdftotext or Chromium in this image: skipped")
        (multiple-value-bind (text pages truncated) (pdf-text pdf)
          (is (stringp text))
          (is (search "SaunaCore stove, 8 kW" text) "the line item reads back")
          (is (search "$2,450.00" text))
          (is (eql 1 pages) "with the pages read")
          (is (not truncated))
          (is (search "could not be read" (pdf-text (map '(vector (unsigned-byte 8)) #'char-code "not a pdf at all")))
              "a file that is not a PDF says so, rather than returning nothing")
          (let ((blank (%make-pdf "<html><body></body></html>")))
            (when blank
              (is (search "no text in it" (pdf-text blank)) "a PDF with no text says it may be scanned pictures")))))))

(deftest a-pdf-report-carries-the-text-not-a-count
  ;; Beta, Alpha, Gamma, 2026-11-21: "cut at NIL characters" and a body of NIL or 24000.
  (let ((one (pdf-report "cert.pdf" 1 nil "Certificate of completion")))
    (is (search "(1 page read)" one))
    (is (search "Certificate of completion" one) "the text is the body")
    (is (not (search "NIL" one))))
  (let ((long (pdf-report "manual.pdf" 40 t "Step one: unpack the stove.")))
    (is (search "40 pages read, the first 40; cut at 24000 characters" long))
    (is (search "Step one: unpack the stove." long) "a cut document still carries its text")
    (is (not (search "NIL" long)))))

(run-suite "api-mail-pdf")
