#lang racket/base

;; Troupe desktop entry: glaze runs the engine behind the system WebView.
;; Window behavior stays here; product logic stays in troupe/core and
;; shared/engine/ (see AGENTS.md).

(require glaze
         racket/runtime-path
         "shared/engine/main.rkt")

(define-runtime-path public "public")

(module+ main
  (start-delivery-worker!)
  (run-app #:public-dir public
           #:api api
           #:title "Troupe"
           #:width 1240
           #:height 820
           #:app-id troupe-app-id
           #:window-state #t
           ;; The page's theme choice drives the native window chrome so
           ;; the title bar and the content never disagree.
           #:on-ready
           (lambda (wv _url)
             (set-shell-appearance-setter!
              (lambda (mode)
                (webview-set-appearance! wv (string->symbol mode)))))))

(provide api troupe-app-id public)
