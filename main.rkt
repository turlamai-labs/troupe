#lang racket/base

;; Troupe desktop entry: glaze runs the engine behind the system WebView.
;; Window behavior stays here; product logic stays in troupe/core and
;; shared/engine/ (see AGENTS.md).

(require glaze
         racket/random
         racket/runtime-path
         "shared/engine/main.rkt"
         (only-in "troupe/core/account-id.rkt" shell-token))

(define-runtime-path public "public")

;; The window's API token: minted here so account-http.rkt can tell the
;; owner's window from a browser that reached the loopback server.
(define shell-api-token
  (apply string-append
         (for/list ([b (in-list (bytes->list (crypto-random-bytes 16)))])
           (define s (number->string b 16))
           (if (= (string-length s) 1) (string-append "0" s) s))))

;; `raco exe` prints every non-void result of the entry module's top-level
;; forms, and run-app returns 'webview and its teardown procedure. In a
;; GUI-subsystem executable that print makes the Racket runtime open a
;; console window, which then stays open after exit. run-app returns two
;; values, which `void` cannot take, so they are bound and dropped
;; (tests/silent-entry-test.rkt keeps the body that way).
(module+ main
  (void (start-delivery-worker!))
  (parameterize ([shell-token shell-api-token])
  (let-values ([(_webview _teardown)
                (run-app #:public-dir public
                         #:api api
                         #:api-token shell-api-token
                         #:title "Troupe"
                         #:width 1240
                         #:height 820
                         #:app-id troupe-app-id
                         #:window-state #t
                         ;; The page's theme choice drives the native window
                         ;; chrome so the title bar and the content never
                         ;; disagree.
                         #:on-ready
                         (lambda (wv _url)
                           (set-shell-appearance-setter!
                            (lambda (mode)
                              (webview-set-appearance! wv (string->symbol mode))))))])
    (void))))

(provide api troupe-app-id public)
