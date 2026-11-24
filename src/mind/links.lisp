(in-package #:pai-v3.mind)

;;; Links in mail, tokenized beyond the domain (operator, 2026-11-22, after the
;;; GMICloud exposure: signing, reset and sign-in links are credentials). A web
;;; address whose path or query goes beyond its host is shown to the model as
;;;   https://host/…#link-3f9a2c1b07
;;; so it can see that a link exists and where it goes, and nothing more. The
;;; real address is kept here, by a ledger event so a rebuild keeps it, and is
;;; put back only where a tool uses it (web_fetch, the browser), so it reaches
;;; the site itself and never a model. The token is the address's own digest, so
;;; one link always reads the same, in a notice, a search and a read.

(define-event-type "link.kept" :schema (("token" :string) ("url" :string)))

(define-projection "link_tokens"
  :kind :inline
  :consumes ("link.kept")
  :tables ("CREATE TABLE IF NOT EXISTS link_tokens (token TEXT PRIMARY KEY, url TEXT NOT NULL, kept_at TEXT NOT NULL)")
  :entity (lambda (e) (obj-get (event-payload e) "token"))
  :reduce (lambda (db e)
            (let ((p (event-payload e)))
              (sql-exec db "INSERT OR IGNORE INTO link_tokens(token,url,kept_at) VALUES(?1,?2,?3)"
                        (obj-get p "token") (obj-get p "url") (event-at e)))))

(defparameter +link-marker+ "#link-")

(defun %url-end (text start)
  "Where the address starting at START ends: at whitespace or a closing
bracket or quote, less trailing punctuation."
  (let ((end (or (position-if (lambda (c) (or (member c '(#\Space #\Tab #\Newline #\Return #\< #\> #\" #\' #\) #\] #\}))
                                              (char= c (code-char 160))))
                              text :start start)
                 (length text))))
    (loop while (and (> end start) (find (char text (1- end)) ".,;:!?")) do (decf end))
    end))

(defun %host-end (url)
  "Index just past scheme://host[:port] in URL."
  (let ((from (+ 3 (search "://" url))))
    (or (position-if (lambda (c) (find c "/?#")) url :start from) (length url))))

(defun link-token (kernel url)
  "The token for URL, keeping it if new."
  (let ((token (subseq (pai-v3.kernel::sha256-hex url) 0 10)))
    (unless (sql-value (kernel-db kernel) "SELECT 1 FROM link_tokens WHERE token=?1 LIMIT 1" token)
      (append! kernel "link.kept" (obj "token" token "url" url)))
    token))

(defun tokenize-links (kernel text)
  "TEXT with each http(s) address that has anything after its host shown as
https://host/…#link-TOKEN. Bare domains, and addresses already tokenized, stay."
  (if (not (and (stringp text) (search "http" text)))
      text
      (with-output-to-string (out)
        (let ((i 0) (n (length text)))
          (loop
            (let ((at (let ((a (search "http://" text :start2 i)) (b (search "https://" text :start2 i)))
                        (cond ((and a b) (min a b)) (t (or a b))))))
              (when (null at) (write-string text out :start i) (return))
              (write-string text out :start i :end at)
              (let* ((end (%url-end text at)) (url (subseq text at end)) (host (%host-end url)))
                (if (or (<= (length url) (+ host 1)) (search +link-marker+ url))
                    (write-string url out)
                    (format out "~a/…~a~a" (subseq url 0 host) +link-marker+ (link-token kernel url)))
                (setf i end))
              (when (>= i n) (return))))))))

(defun resolve-link (kernel url)
  "URL with a tokenized link put back, for a tool about to use it; URL as is otherwise."
  (let ((at (and (stringp url) (search +link-marker+ url))))
    (or (and at
             (let ((token (subseq url (+ at (length +link-marker+)) (min (length url) (+ at (length +link-marker+) 10)))))
               (sql-value (kernel-db kernel) "SELECT url FROM link_tokens WHERE token=?1 LIMIT 1" token)))
        url)))

(defun keep-anchor-links (html)
  "HTML with each <a href=\"X\">text</a> written as text (X), so a link survives
conversion to text (which drops tags, and with them every address)."
  (if (not (and (stringp html) (search "<a" html :test #'char-equal)))
      html
      (with-output-to-string (out)
        (let ((i 0) (n (length html)))
          (loop
            (let ((open (search "<a" html :start2 i :test #'char-equal)))
              (when (or (null open) (>= (+ open 2) n)) (write-string html out :start i) (return))
              (let ((next (char html (+ open 2))))
                (if (not (member next '(#\Space #\Tab #\Newline #\Return)))
                    (progn (write-string html out :start i :end (+ open 2)) (setf i (+ open 2)))
                    (let* ((tag-end (or (position #\> html :start open) n))
                           (href-at (search "href=" html :start2 open :end2 tag-end :test #'char-equal))
                           (quote-c (and href-at (< (+ href-at 5) n) (char html (+ href-at 5))))
                           (url (and quote-c (member quote-c '(#\" #\'))
                                     (let ((close (position quote-c html :start (+ href-at 6) :end tag-end)))
                                       (and close (subseq html (+ href-at 6) close)))))
                           (close-a (search "</a>" html :start2 tag-end :test #'char-equal)))
                      (cond ((and url close-a (search "http" url))
                             (write-string html out :start i :end close-a)
                             (format out " (~a)" (%decode-entities url))
                             (setf i close-a))
                            (t (write-string html out :start i :end (min n (1+ tag-end)))
                               (setf i (min n (1+ tag-end))))))))
              (when (>= i n) (return))))))))
