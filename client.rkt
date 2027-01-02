#lang racket/base

;; Troupe desktop client: the window shows a troupe-server's page and
;; this computer offers its engines to that server as a node. The page
;; is the server's own (data and conversations live there); the node
;; polls the server over HTTPS, runs a turn with a local engine when one
;; is dispatched, and streams the events back. Nothing reaches this
;; computer from the network: every connection is made from here.
;;
;;   racket client.rkt                       ; the connect page, or the last server
;;   racket client.rkt --server https://host  ; the connect page with the address filled in
;;
;; main.rkt stays the local app: its data, engines and page are all on
;; this computer, and its Devices page has the same connect form.

(require glaze
         glaze/api-macros
         glaze/types
         racket/string
         racket/runtime-path
         (only-in "troupe/core/accounts.rkt" troupe-root)
         "troupe/core/client-config.rkt")

(define-runtime-path client-dir "client")

;; The window remembers its size under its own id, apart from the local
;; app's window.
(define client-app-id "com.turlamai.troupe.client")

(define webview-box (box #f))
(define local-url-box (box #f))

;; The window follows the connection: the server's page when
;; connected, the local connect page otherwise.
(define (navigate! server)
  (define wv (unbox webview-box))
  (when wv
    (webview-navigate wv (if server (string-append server "/") (unbox local-url-box)))))

(define-api-routes client-routes
  [(POST "api/client/status" #:returns GValue)
   (client-status)
   (define cfg (client-config))
   (hasheq 'ok #t
           'connected (and (client-connected?) (current-node) #t)
           'server (and cfg (hash-ref cfg 'server ""))
           'account (and cfg (hash-ref cfg 'name ""))
           'device (and cfg (hash-ref cfg 'device ""))
           'node (client-node-status))]
  [(POST "api/client/connect" #:returns GValue)
   (client-connect [server GString] [name GString] [password GString] [device GString])
   (with-handlers ([exn:fail? (lambda (e) (error-response 401 (exn-message e) "bad-credentials"))])
     (client-connect! server name password device)
     (hasheq 'ok #t))]
  [(POST "api/client/disconnect" #:returns GValue)
   (client-disconnect)
   (client-disconnect!)
   (hasheq 'ok #t)])

(module+ main
  (define args (vector->list (current-command-line-arguments)))
  (define given
    (for/or ([a (in-list args)] [i (in-naturals)])
      (and (string=? a "--server") (< (add1 i) (length args)) (list-ref args (add1 i)))))
  (define cfg (client-config))
  (cond
    [(not cfg)
     (when given
       (save-client! (hasheq 'server (client-server-root given) 'name "" 'device (client-device-name) 'token "")))]
    [given (save-client! (hash-set cfg 'server (client-server-root given)))]
    [else (void)])
  ;; A saved token the server still accepts starts the node before the
  ;; window opens; otherwise the connect page asks again.
  (define saved (client-config))
  (when (and saved (non-empty-string? (hash-ref saved 'token "")))
    (if (token-valid? (hash-ref saved 'server "") (hash-ref saved 'token ""))
        (client-start-node!)
        (client-disconnect!)))
  (current-client-navigate navigate!)
  (let-values ([(_w teardown)
                (run-app #:public-dir client-dir
                         #:api client-routes
                         #:api-token #t
                         #:title "Troupe"
                         #:width 1240
                         #:height 820
                         #:app-id client-app-id
                         #:window-state #t
                         #:on-ready
                         (lambda (wv url)
                           (set-box! webview-box wv)
                           (set-box! local-url-box url)
                           (when (and (client-connected?) (current-node)) (navigate! (hash-ref (client-config) 'server "")))))])
    (void teardown)))
