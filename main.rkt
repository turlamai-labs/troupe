#lang racket/base

;; Troupe desktop entry: glaze runs the engine behind the system WebView.
;; Window behavior stays here; product logic stays in troupe/core and
;; shared/engine/ (see AGENTS.md).

(require glaze
         racket/random
         racket/runtime-path
         racket/string
         "shared/engine/main.rkt"
         (only-in "troupe/core/client-config.rkt" client-config client-connected? client-start-node! client-page-url
                  client-disconnect! token-valid? token-status current-client-navigate current-node)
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
;; The window's webview and the local page's address: the cloud
;; service switches the window between the local page and a server's.
(define troupe-window (box #f))
(define troupe-window-url (box #f))
(define (show-server! server)
  (webview-navigate (unbox troupe-window)
                    (if server (client-page-url server) (unbox troupe-window-url))))
(void
 (current-client-navigate
  (lambda (server) (when (unbox troupe-window) (show-server! server)))))

;; A saved cloud connection starts this computer's node with the app.
;; Only a server that refuses the token ends the connection; a server
;; that cannot be reached right now keeps it.
(void (when (and (client-connected?)
                 (eq? 'invalid (token-status (hash-ref (client-config) 'server "") (hash-ref (client-config) 'token ""))))
         (client-disconnect!)))
(void (client-start-node!))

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
                         (lambda (wv u)
                           (set-box! troupe-window-url u)
                           (set-box! troupe-window wv)
                           ;; The Window menu moves between this computer's
                           ;; page and the connected server's; the server's
                           ;; page is the window's when the app starts
                           ;; connected, since that is what the connection is
                           ;; for.
                           (define server (and (client-connected?) (current-node) (hash-ref (client-config) 'server #f)))
                           (webview-set-menu! wv
                             (list (make-menu "窗口 / Window"
                                     (list (make-menu-item "本地工作区 / This computer"
                                                           #:id "local"
                                                           #:action (lambda () (show-server! #f)))
                                           (make-menu-item (if server
                                                               (string-append "服务器工作区 / Server: " (regexp-replace #rx"^https?://" server ""))
                                                               "服务器工作区 / Server workspace")
                                                           #:id "server"
                                                           #:enabled? (and server #t)
                                                           #:action (lambda () (show-server! (hash-ref (client-config) 'server ""))))))))
                           (when server (show-server! server))
                           (set-shell-appearance-setter!
                            (lambda (mode)
                              (webview-set-appearance! wv (string->symbol mode))))))])
    (void))))

(provide api troupe-app-id public)
