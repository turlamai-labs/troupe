#lang racket/base

;; Troupe desktop entry: glaze runs the engine behind the system WebView.
;; Window behavior stays here; product logic stays in troupe/core and
;; shared/engine/ (see AGENTS.md).

(require glaze
         racket/runtime-path
         "shared/engine/main.rkt")

(define-runtime-path public "public")

;; `raco exe` prints every non-void result of the entry module's top-level
;; forms, and run-app returns 'webview and its teardown procedure. In a
;; GUI-subsystem executable that print makes the Racket runtime open a
;; console window, which then stays open after exit. run-app returns two
;; values, which `void` cannot take, so they are bound and dropped
;; (tests/silent-entry-test.rkt keeps the body that way).
(module+ main
  (void (start-delivery-worker!))
  (let-values ([(_webview _teardown)
                (run-app #:public-dir public
                         #:api api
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
    (void)))

(provide api troupe-app-id public)
