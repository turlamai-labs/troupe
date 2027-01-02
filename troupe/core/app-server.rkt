#lang racket/base

;; The loopback server an application is served through: its pages, so
;; a page and its backend share one origin and the page's own fetches
;; to `api/…` work; its `/apps/<id>/api/…`, forwarded to the backend
;; with the app's token; and the `agent/` and `notify` routes a backend
;; calls back on, which the shell wires to the troupe's operations.
;; Only the loopback interface is bound and the Host header is
;; checked, so a page on the network cannot make the owner's browser
;; read an app through this server.
;;
;; Nothing here knows which engine built an app or what a backend is
;; written in; that is app-backends' business.

(require json
         racket/file
         racket/format
         racket/list
         racket/path
         racket/tcp
         racket/string
         "net.rkt"
         (only-in "apps.rkt" find-app app-scope application-source-path application-archived application-status)
         (only-in "app-backends.rkt" backend-ensure-running! backend-state-status backend-state-port backend-state-error app-token!))

(provide start-app-server!
         stop-app-server!
         app-server-origin
         app-server-port
         app-url
         current-agent-api-handler
         current-notify-handler
         (struct-out exn:fail:app-callback)
         mime-type
         static-path
         host-allowed?)

;; A loopback request from a backend to the agent API: (id path body)
;; answers a jsexpr or raises. Set by the shell; #f answers 404.
(define current-agent-api-handler (make-parameter #f))
;; (id method body) for a notification; the same contract.
(define current-notify-handler (make-parameter #f))

;; A handler's refusal with the status it wants answered (400, 404).
(struct exn:fail:app-callback exn:fail (status) #:transparent)

(define server-custodian (box #f))
(define server-port (box #f))

(define (app-server-port) (unbox server-port))

(define (app-server-origin)
  (define p (unbox server-port))
  (and p (format "http://127.0.0.1:~a" p)))

;; Where an app's live files are served.
(define (app-url id [path ""])
  (define o (app-server-origin))
  (and o (format "~a/apps/~a/~a" o id path)))

;; ---------- parts of a request -------------------------------------------------------------

(define content-types
  (hash "html" "text/html; charset=utf-8" "htm" "text/html; charset=utf-8"
        "css" "text/css; charset=utf-8" "js" "text/javascript; charset=utf-8" "mjs" "text/javascript; charset=utf-8"
        "json" "application/json; charset=utf-8" "map" "application/json; charset=utf-8"
        "txt" "text/plain; charset=utf-8" "md" "text/markdown; charset=utf-8" "csv" "text/csv; charset=utf-8"
        "svg" "image/svg+xml" "png" "image/png" "jpg" "image/jpeg" "jpeg" "image/jpeg" "gif" "image/gif"
        "webp" "image/webp" "avif" "image/avif" "ico" "image/x-icon" "bmp" "image/bmp"
        "woff" "font/woff" "woff2" "font/woff2" "ttf" "font/ttf" "otf" "font/otf" "eot" "application/vnd.ms-fontobject"
        "wasm" "application/wasm" "pdf" "application/pdf" "xml" "application/xml; charset=utf-8"
        "mp4" "video/mp4" "webm" "video/webm" "mp3" "audio/mpeg" "ogg" "audio/ogg" "wav" "audio/wav"
        "webmanifest" "application/manifest+json"))

(define (mime-type name)
  (define m (regexp-match #rx"[.]([A-Za-z0-9]+)$" name))
  (hash-ref content-types (and m (string-downcase (second m))) "application/octet-stream"))

;; The file a path under an app names, or #f when the path leaves the
;; app's directory or names a reserved prefix. Pure, so it can be
;; tested; `root` is the app's source directory.
(define (static-path root path)
  (define decoded (with-handlers ([exn:fail? (lambda (_) path)]) (percent-decode path)))
  (define parts (regexp-split #rx"/+" (string-trim decoded "/" #:repeat? #t)))
  (define (clean? p)
    (and (not (member p '("" "." "..")))
         (not (for/or ([c (in-string p)]) (or (char=? c #\\) (char<? c #\space))))
         #t))
  (and (positive? (string-length decoded))
       (andmap clean? parts)
       (not (member (car parts) '("api" "agent" "troupe")))
       (let ([target (if (directory-exists? root) (apply build-path root parts) #f)])
         (cond [(not target) #f]
               [(directory-exists? target)
                (define index (build-path target "index.html"))
                (and (file-exists? index) index)]
               [(file-exists? target) target]
               [else #f]))))

(define (percent-decode s)
  (define out (open-output-string))
  (let loop ([i 0])
    (cond [(>= i (string-length s)) (get-output-string out)]
          [(and (< (+ i 2) (string-length s)) (char=? (string-ref s i) #\%))
           (define n (with-handlers ([exn:fail? (lambda (_) #f)]) (string->number (substring s (add1 i) (+ i 3)) 16)))
           (if n (begin (write-char (integer->char n) out) (loop (+ i 3))) (begin (write-char #\% out) (loop (add1 i))))]
          [else (write-char (string-ref s i) out) (loop (add1 i))])))

;; The Host a loopback request must carry: the loopback address and
;; this port, so another site's name resolving here is refused.
(define (host-allowed? host port)
  (define expected (list (format "127.0.0.1:~a" port) (format "localhost:~a" port)))
  (and (string? host) (for/or ([e (in-list expected)]) (string-ci=? host e)) #t))

;; ---------- one connection ----------------------------------------------------------------

(define max-body-bytes (* 1024 1024))

;; (method path headers) or #f; headers are lowercase-name pairs.
(define (read-request in)
  (define request-line (read-line in 'any))
  (and (string? request-line)
       (let ([parts (string-split request-line)])
         (and (>= (length parts) 2)
              (let loop ([hs '()])
                (define l (read-line in 'any))
                (cond [(or (eof-object? l) (string=? l "")) (list (first parts) (second parts) (reverse hs))]
                      [else (loop (cons (header-piece l) hs))]))))))

(define (header-ref headers name [default #f])
  (define n (string-downcase name))
  (or (for/first ([h (in-list headers)] #:when (string=? (car h) n)) (cdr h)) default))

;; "Name: value" into (cons name value); the value may itself hold colons.
(define (header-piece line)
  (define pieces (map string-trim (string-split line ":" #:trim? #t)))
  (cons (string-downcase (if (null? pieces) "" (car pieces)))
        (if (null? (cdr pieces)) "" (string-join (cdr pieces) ":"))))

(define reasons
  (hash 200 "OK" 204 "No Content" 400 "Bad Request" 403 "Forbidden" 404 "Not Found"
        405 "Method Not Allowed" 413 "Payload Too Large" 500 "Internal Server Error"
        502 "Bad Gateway" 503 "Service Unavailable" 504 "Gateway Timeout"))

(define (respond out status headers body)
  (fprintf out "HTTP/1.1 ~a ~a\r\n" status (hash-ref reasons status "Status"))
  (for ([h (in-list headers)]) (fprintf out "~a: ~a\r\n" (car h) (cdr h)))
  (fprintf out "Content-Length: ~a\r\nConnection: close\r\n\r\n" (bytes-length body))
  (write-bytes body out)
  (flush-output out))

(define (respond-json out status value)
  (respond out status (list (cons "Content-Type" "application/json; charset=utf-8")
                            (cons "Cache-Control" "no-store"))
           (string->bytes/utf-8 (json-encode value))))

(define (json-error message [extra '()])
  (apply hash (append (list "error" message) extra)))

(define (read-body in headers)
  (define n (let ([v (header-ref headers "content-length")]) (and v (string->number v))))
  (cond [(not n) #""]
        [(> n max-body-bytes) #f]
        [else (define b (make-bytes n)) (define got (read-bytes! b in 0 n)) (if got (subbytes b 0 got) #"")]))

;; The Origin a page's request carries is the server's own: another
;; site's page cannot call an app's API through the owner's browser.
(define (origin-allowed? headers port)
  (define origin (header-ref headers "origin"))
  (define allowed (list (format "http://127.0.0.1:~a" port) (format "http://localhost:~a" port)))
  (or (not origin) (member origin allowed)))

(define (handle! in out port)
  (define req (read-request in))
  (cond [(not req) (respond out 400 '() #"bad request")]
        [(not (host-allowed? (header-ref (third req) "host") port)) (respond out 403 '() #"forbidden")]
        [(not (origin-allowed? (third req) port)) (respond out 403 '() #"forbidden")]
        [else (route! in out port (first req) (second req) (third req))]))

;; Runs thunk in the account and workspace that own the application:
;; the record, its files and its backend all live under that scope.
(define (in-app-scope id thunk)
  (define s (app-scope id))
  (if s
      (let loop ([bindings s])
        (if (null? bindings)
            (thunk)
            (parameterize ([(caar bindings) (cdar bindings)]) (loop (cdr bindings)))))
      (thunk)))

(define (route! in out port method target headers)
  (define path (car (string-split target "?")))
  (define m (regexp-match #px"^/apps/([A-Za-z0-9_-]+)(?:/(.*))?$" path))
  (cond [(string=? path "/health") (respond-json out 200 (hash "ok" #t))]
        [(not m) (respond out 404 '() #"not found")]
        [else
         (define id (second m))
         (define rest (or (third m) ""))
         (define a (in-app-scope id (lambda () (find-app id))))
         (cond [(string-prefix? rest "api/")
                (if (member method '("GET" "POST"))
                    (in-app-scope id (lambda () (proxy! out id a (substring rest 4) headers (read-body in headers))))
                    (respond out 405 '() #"GET or POST"))]
               [(or (string=? rest "agent") (string-prefix? rest "agent/"))
                (if (member method '("GET" "POST" "DELETE"))
                    (callback! out id "agent" method (if (string=? rest "agent") "" (substring rest 6)) headers (read-body in headers))
                    (respond out 405 '() #"GET, POST or DELETE"))]
               [(string=? rest "notify")
                (if (member method '("GET" "POST")) (callback! out id "notify" method "" headers (read-body in headers)) (respond out 405 '() #"GET or POST"))]
               [(string=? method "GET") (in-app-scope id (lambda () (serve-static! out a rest)))]
               [else (respond out 405 '() #"GET only")])]))

;; ---------- static files ---------------------------------------------------------------------

(define (serve-static! out a rest)
  (cond [(or (not a) (application-archived a) (not (string=? (application-status a) "ready")))
         (respond out 404 '() #"not found")]
        [else
         (define file (and (string=? rest "") (static-path (application-source-path a) "index.html")))
         (define chosen (or file (and (not (string=? rest "")) (static-path (application-source-path a) rest))))
         (if (and chosen (file-exists? chosen))
             (respond out 200 (list (cons "Content-Type" (mime-type (path->string (file-name-from-path chosen))))
                                    (cons "Cache-Control" "no-store")
                                    (cons "X-Content-Type-Options" "nosniff")
                                    (cons "Referrer-Policy" "no-referrer"))
                      (file->bytes chosen))
             (respond out 404 '() #"not found"))]))

;; ---------- the backend's own API --------------------------------------------------------------

;; `/apps/<id>/api/<endpoint>`: the backend answers, Troupe forwards
;; with the app's token so the backend can tell Troupe from anyone else.
(define (proxy! out id a endpoint headers body)
  (cond [(not a) (respond-json out 404 (json-error "no such application" (list "id" id)))]
        [(not body) (respond-json out 413 (json-error "body too large"))]
        [else
         (define st (backend-ensure-running! id (application-source-path a)))
         (cond [(not (string=? (backend-state-status st) "running"))
                (respond-json out 503 (json-error (format "backend not running: ~a" (backend-state-error st)) (list "state" (backend-state-status st))))]
               [else
                (define answer
                  (http-request "POST" "127.0.0.1" (backend-state-port st) (string-append "/" endpoint)
                                (hash "Content-Type" (or (header-ref headers "content-type") "application/json")
                                      "X-Troupe-App-Token" (app-token! id))
                                body 60))
                (define status (first answer))
                (define back-headers (map header-piece (second answer)))
                (cond [(zero? status) (respond-json out 502 (json-error "the backend did not answer"))]
                      [else (respond out status (list (cons "Content-Type" (or (header-ref back-headers "content-type") "application/json"))
                                                      (cons "Cache-Control" "no-store"))
                                      (third answer))])])]))

;; `/apps/<id>/agent/…` and `/apps/<id>/notify`: only the backend, and
;; only with its token.
(define (callback! out id kind method path headers body)
  (define token (or (header-ref headers "x-troupe-app-token") ""))
  (cond [(not (string=? token (app-token! id))) (respond-json out 403 (json-error "bad token"))]
        [(not body) (respond-json out 413 (json-error "body too large"))]
        [else
         (define handler (if (string=? kind "agent") (current-agent-api-handler) (current-notify-handler)))
         (define raw (bytes->string/utf-8 body))
         (define value (if (string=? (string-trim raw) "") (hash) (with-handlers ([exn:fail? (lambda (_) #f)]) (string->jsexpr raw))))
         (cond [(not handler) (respond-json out 404 (json-error "not supported"))]
               [(not value) (respond-json out 400 (json-error "body must be JSON"))]
               [else
                (with-handlers ([exn:fail:app-callback? (lambda (e) (respond-json out (exn:fail:app-callback-status e) (json-error (exn-message e))))]
                                [exn:fail? (lambda (e) (respond-json out 500 (json-error (exn-message e))))])
                  (respond-json out 200 (if (string=? kind "agent") (handler id method path value) (handler id method value))))])]))

;; ---------- the server ------------------------------------------------------------------------

(define (serve-connection! in out port)
  (with-handlers ([exn:fail? (lambda (e) (eprintf "app-server: ~a\n" (exn-message e)))]) (handle! in out port))
  (with-handlers ([exn:fail? void]) (close-input-port in))
  (with-handlers ([exn:fail? void]) (close-output-port out)))

(define (start-app-server!)
  (define l (tcp-listen 0 16 #t "127.0.0.1"))
  (define-values (_host port _ip _zero) (tcp-addresses l #t))
  (set-box! server-port port)
  (define cust (make-custodian))
  (set-box! server-custodian cust)
  (parameterize ([current-custodian cust])
    (thread
     (lambda ()
       (let loop ()
         (with-handlers ([exn:fail:network? void])
           (define-values (in out) (tcp-accept l))
           (thread (lambda () (serve-connection! in out port))))
         (loop)))))
  (app-server-origin))

(define (stop-app-server!)
  (define cust (unbox server-custodian))
  (when cust (custodian-shutdown-all cust))
  (set-box! server-custodian #f)
  (set-box! server-port #f))
