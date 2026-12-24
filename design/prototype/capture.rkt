#lang racket/base

;; Prototype capture — opens the design prototype in the real system
;; WebView (the same shell as the desktop product) and captures the core
;; screens in both themes at desktop and phone widths for review. Fixture
;; data lives in the prototype itself.
;;
;;   racket capture.rkt [<output-dir>]
;;
;; Prints the capture paths. The prototype accepts ?lang=, ?theme=, ?view=,
;; ?demo= and ?panel= so each capture is reproducible.

(require glaze
         racket/file
         racket/format
         racket/runtime-path
         racket/string)

(define-runtime-path here ".")
(define out-dir (if (> (vector-length (current-command-line-arguments)) 0)
                    (vector-ref (current-command-line-arguments) 0)
                    (build-path (find-system-path 'temp-dir) "troupe-proto-shots")))
(make-directory* out-dir)

;; (name view query-extra) — captured in each theme.
(define desktop-shots
  '(("chat" "chat" "")
    ("chat-panel" "chat" "&panel=1")
    ("chat-working" "chat" "&demo=working")
    ("chat-error" "chat" "&demo=error")
    ("members" "members" "")
    ("watch" "watch" "")
    ("ledger" "ledger" "")
    ("apps" "apps" "")
    ("app-open" "apps" "&app=board&history=1")
    ("app-building" "apps" "&app=deps")
    ("app-failed" "apps" "&app=standup")
    ("apps-new" "apps" "&app=new")
    ("settings" "settings" "")))
(define themes '("dark" "light"))
;; Optional second argument: capture only the shots whose name matches.
(define only
  (and (> (vector-length (current-command-line-arguments)) 1)
       (regexp (vector-ref (current-command-line-arguments) 1))))
(define (selected? shot) (or (not only) (regexp-match? only (car shot))))

(define (wait-until ok? ms)
  (define deadline (+ (current-inexact-milliseconds) ms))
  (let loop ()
    (cond [(ok?) #t]
          [(>= (current-inexact-milliseconds) deadline) #f]
          [else (sleep 0.15) (loop)])))

(define shots '())

(define (capture! wv base name theme extra)
  (define target
    (string-append base (if (regexp-match? #rx"\\?" base) "&" "?")
                   (format "lang=zh&theme=~a&view=~a~a" theme (cadr (assq name (map (lambda (s) (cons (car s) s)) desktop-shots))) extra)))
  (webview-navigate wv target)
  (webview-set-appearance! wv (string->symbol theme))
  (wait-until (lambda () (and (string-contains? (webview-url wv) (format "view=~a" (cadr (assq name (map (lambda (s) (cons (car s) s)) desktop-shots)))))
                              (equal? (webview-title wv) "Troupe · 原型")))
              8000)
  (sleep 0.6)
  (define path (build-path out-dir (format "proto-~a-~a.png" name theme)))
  (webview-capture! wv path)
  (set! shots (cons path shots)))

(define (capture-desktop)
  (define-values (_kind stop)
    (run-app #:public-dir here
             #:title "Troupe · 原型"
             #:width 1440
             #:height 900
             #:app-id "io.glaze.Troupe.prototype"
             #:window-state #f
             #:on-ready
             (lambda (wv url)
               (for ([theme (in-list themes)])
                 (for ([shot (in-list desktop-shots)]
                       #:when (selected? shot))
                   (capture! wv url (car shot) theme (caddr shot))))
               (webview-close wv))))
  (stop))

(define (capture-phone)
  (define-values (_kind stop)
    (run-app #:public-dir here
             #:title "Troupe · 手机宽度评审"
             #:width 1420
             #:height 920
             #:app-id "io.glaze.Troupe.prototype.phone"
             #:window-state #f
             #:on-ready
             (lambda (wv url)
               (webview-navigate wv (string-append (regexp-replace #rx"[^/]*$" (string-trim url) "") "frames.html"))
               (sleep 2.5)
               (define path (build-path out-dir "proto-phone-frames.png"))
               (webview-capture! wv path)
               (set! shots (cons path shots))
               (webview-close wv))))
  (stop))

(capture-desktop)
(unless only (capture-phone))

(define failed '())
(for ([path (in-list (reverse shots))])
  (define ok? (and (file-exists? path) (> (file-size path) 0)))
  (printf "[capture] ~a = ~a\n" path (if ok? "ok" "MISSING"))
  (unless ok? (set! failed (cons path failed))))

(unless (null? failed)
  (eprintf "[capture] missing captures: ~a\n" failed)
  (exit 1))
