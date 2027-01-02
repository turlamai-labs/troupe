#lang racket/base

;; Reads every conversation of the local installation and posts it to a
;; Troupe server the desktop app signed in to. Read-only: this module
;; never writes the local history. Conversations go out in batches; the
;; server skips the ones it already has. The HTTP helper here is the
;; same hand-rolled TCP + TLS POST the node client uses, kept small so
;; the Core stays linkable without a web-server stack.

(provide import-local!)

(require json
         net/url
         openssl
         racket/format
         racket/list
         racket/port
         racket/string
         racket/tcp
         "agents.rkt"
         "history.rkt")

;; ---------- HTTP --------------------------------------------------------------------

(define (split-server server)
  (define u (string->url server))
  (define scheme (or (url-scheme u) "http"))
  (define host (url-host u))
  (unless host (raise-argument-error 'import-local! "http://host[:port][/prefix] url" server))
  (define port (or (url-port u) (if (equal? scheme "https") 443 80)))
  (define base (string-join (map path/param-path (url-path u)) "/"))
  (values scheme host port base))

(define (join-path base route)
  (define parts (append (filter non-empty-string? (string-split base "/"))
                        (filter non-empty-string? (string-split route "/"))))
  (string-append "/" (string-join parts "/")))

(define (read-headers in)
  (let loop ([hs '()])
    (define l (read-line in 'any))
    (cond [(or (eof-object? l) (string=? (string-trim l) "")) (reverse hs)]
          [else
           (define m (regexp-match #rx"^([^:]*):(.*)$" l))
           (loop (if m (cons (cons (string-trim (second m)) (string-trim (third m))) hs) hs))])))

(define (header-lookup headers name)
  (for/or ([h (in-list headers)])
    (and (string-ci=? (car h) name) (cdr h))))

(define (read-bytes* in n)
  (define b (make-bytes n))
  (define got (read-bytes! b in 0 n))
  (if (and got (= got n)) b (subbytes b 0 (or got 0))))

(define (read-body in headers)
  (define clen (let ([v (header-lookup headers "content-length")]) (and v (string->number v))))
  (define chunked? (header-lookup headers "transfer-encoding"))
  (cond
    [(and chunked? (regexp-match? #px"chunked" chunked?))
     (with-output-to-bytes
      (lambda ()
        (let loop ()
          (define l (read-line in 'any))
          (define n (and (string? l) (string->number (car (string-split l ";")) 16)))
          (when (and n (> n 0))
            (write-bytes (read-bytes* in n))
            (read-line in 'any)
            (loop)))))]
    [clen (read-bytes* in clen)]
    [else (or (port->bytes in) #"")]))

;; The wire hashes here carry string keys for readability while history
;; entries carry symbol keys; the JSON writer wants symbol keys, so every
;; string key is converted on the way out.
(define (symbolize v)
  (cond
    [(hash? v)
     (for/hash ([k (in-hash-keys v)])
       (values (if (string? k) (string->symbol k) k) (symbolize (hash-ref v k))))]
    [(list? v) (map symbolize v)]
    [(pair? v) (cons (symbolize (car v)) (symbolize (cdr v)))]
    [else v]))

;; One JSON POST over plain HTTP or TLS. Answers (values status jsexpr-or-#f).
;; A custodian thread closes the connection after `timeout` seconds so a
;; stuck server cannot hang the import.
(define (post-json server token route payload timeout)
  (define-values (scheme host port base-path) (split-server server))
  (define path (join-path base-path route))
  (define body (jsexpr->bytes (symbolize payload)))
  (define headers
    (list (cons "Content-Type" "application/json; charset=utf-8")
          (cons "X-Troupe-Session" token)
          (cons "Connection" "close")))
  (define cust (make-custodian))
  (define timer (thread (lambda () (sleep timeout) (custodian-shutdown-all cust))))
  (define result
    ;; The inner call answers two values; a failed request answers
    ;; (list 0 #f) the same way, so the handler wraps both in a list.
    (with-handlers ([exn:fail? (lambda (e) (eprintf "post-json failed: ~a\n" (exn-message e)) (list 0 #f))])
      (call-with-values
       (lambda ()
         (parameterize ([current-custodian cust])
        (define-values (in out)
          (if (equal? scheme "https") (ssl-connect host port) (tcp-connect host port)))
        (define host-header
          (if (member port (list 80 443)) host (format "~a:~a" host port)))
        (fprintf out "POST ~a HTTP/1.1\r\nHost: ~a\r\nContent-Length: ~a\r\n~a\r\n"
                 path host-header (bytes-length body)
                 (apply string-append
                        (for/list ([h (in-list headers)])
                          (format "~a: ~a\r\n" (car h) (cdr h)))))
        (write-bytes body out)
        (flush-output out)
        (define status-line (read-line in 'any))
        (unless (string? status-line) (error 'post-json "no response"))
        (define status (string->number (second (string-split status-line))))
        (define hs (read-headers in))
        (define resp (read-body in hs))
        (close-input-port in)
        (close-output-port out)
        (define j
          (and (not (zero? (bytes-length resp)))
               (with-handlers ([exn:fail? (lambda (_) #f)])
                 (bytes->jsexpr resp))))
        (values status j)))
       list)))
  (kill-thread timer)
  (custodian-shutdown-all cust)
  (apply values result))

;; ---------- local collection ---------------------------------------------------------

;; History entries may carry symbol or string keys; read both spellings.
(define (ref h k [default #f])
  (if (hash? h)
      (hash-ref h k (lambda ()
                      (hash-ref h (if (string? k) (string->symbol k) (symbol->string k)) default)))
      default))

(define (local-roster) (or (load-agents) (default-agents)))

;; The local agent's display name for an agent id, or #f if the id is
;; unknown. The server matches agents by name, never by local id.
(define (agent-name-by-id roster id)
  (and (string? id)
       (for/or ([m (in-list roster)] #:when (equal? (agent-id m) id))
         (agent-name m))))

;; One conversation in the wire shape. The timestamp the local history
;; stamped is dropped: the server stamps its own when it appends. The
;; agent on each entry becomes the local agent's name; the conversation
;; carries the owner agent's name as a fallback.
(define (conversation-wire roster id)
  (define entries (history-load id))
  (define wire-entries
    (for/list ([e (in-list entries)])
      (define name (agent-name-by-id roster (ref e "agent")))
      (define cleaned (hash-remove (hash-remove e "at") 'at))
      (if name (hash-set cleaned "agentName" name) cleaned)))
  (define owner-id (for/or ([e (in-list entries)]) (ref e "agent")))
  (hash "id" id
        "title" (history-title id)
        "archived" (history-archived? id)
        "agentName" (agent-name-by-id roster owner-id)
        "history" wire-entries))

;; Groups conversations so every batch carries at most `batch-size`
;; entries. One conversation that alone exceeds the limit goes on its
;; own; the server enforces its own limit and answers 400.
(define (batch-conversations convs batch-size)
  (define-values (batches current count)
    (for/fold ([batches '()] [current '()] [count 0])
              ([c (in-list convs)])
      (define n (length (ref c "history" '())))
      (cond
        [(and (null? current) (> n batch-size))
         (values (cons (list c) batches) '() 0)]
        [(> (+ count n) batch-size)
         (values (cons current batches) (list c) n)]
        [else (values batches (cons c current) (+ count n))])))
  (reverse (if (null? current) batches (cons current batches))))

;; ---------- entry point ---------------------------------------------------------------

;; Copies every local conversation to `server`, signed in with `token`.
;; Batches hold at most `batch-size` entries; `on-progress` (optional) is
;; called after each batch with a status hash. Answers
;; (hash 'imported n 'skipped (list ids)). Local files are only read.
(define (import-local! #:server server
                      #:token token
                      #:batch-size [batch-size 500]
                      #:on-progress [on-progress #f])
  (define roster (local-roster))
  (define convs (for/list ([id (in-list (history-conversations))])
                  (conversation-wire roster id)))
  (define batches (batch-conversations convs batch-size))
  (define total-imported 0)
  (define total-skipped '())
  (define (report done)
    (when on-progress
      (on-progress (hash 'done done 'total (length batches)
                         'imported total-imported 'skipped total-skipped))))
  (for ([batch (in-list batches)] [index (in-naturals 1)])
    (define-values (status j)
      (post-json server token "/api/import/conversations" (hash "conversations" batch) 60))
    (cond
      [(= status 0) (error 'import-local! "cannot reach ~a" server)]
      [(not (= status 200)) (error 'import-local! "server answered HTTP ~a" status)]
      [(not (and (hash? j) (ref j "ok" #f)))
       (error 'import-local! "server refused the import: ~a"
              (if (hash? j) (ref j "error" j) j))]
      [else
       (set! total-imported (+ total-imported (or (ref j "imported" 0) 0)))
       (set! total-skipped (append total-skipped (or (ref j "skipped" '()) '())))
       (report index)]))
  (hash 'imported total-imported 'skipped total-skipped))
