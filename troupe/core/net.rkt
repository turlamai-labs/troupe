#lang racket/base

;; Outbound HTTPS and a small WebSocket client over TLS. Only what the
;; Lark channel needs: a JSON request and a masked binary socket. No
;; dependency on a web-server stack, so the Core stays linkable from the
;; desktop shell and the CLI alike.

(require json
         net/base64
         openssl
         openssl/sha1
         racket/format
         racket/list
         racket/port
         racket/string
         racket/tcp)

(provide https-request
         http-request
         json-encode
         ws-connect
         ws?
         ws-send!
         ws-recv
         ws-close!
         ws-frame-encode
         ws-frame-decode
         ws-accept-key)

;; ---------- HTTPS -----------------------------------------------------------------
(define (https-request method host path headers [body #f] [timeout 30])
  "One request over TLS. Answers (list status headers body-bytes);
 status 0 means the connection or the read failed."
  (define cust (make-custodian))
  (define timer
    (thread (lambda ()
              (sleep timeout)
              (with-handlers ([exn:fail? void]) (custodian-shutdown-all cust)))))
  (with-handlers ([exn:fail? (lambda (_) (list 0 '() #""))])
    (parameterize ([current-custodian cust])
      (define-values (in out) (ssl-connect host 443))
      (define body-bytes (if (bytes? body) body (if (string? body) (string->bytes/utf-8 body) #"")))
      (fprintf out "~a ~a HTTP/1.1\r\nHost: ~a\r\nContent-Length: ~a\r\nConnection: close\r\n~a\r\n"
               method path host
               (bytes-length body-bytes)
               (apply string-append
                      (for/list ([(k v) (in-hash headers)])
                        (format "~a: ~a\r\n" k v))))
      (when (> (bytes-length body-bytes) 0) (write-bytes body-bytes out))
      (flush-output out)
      (define status-line (read-line in 'any))
      (unless (string? status-line) (error 'https-request "no response"))
      (define status (string->number (second (string-split status-line))))
      (let loop ([hs '()])
        (define l (read-line in 'any))
        (if (or (eof-object? l) (string=? l ""))
            (list status (reverse hs) (read-body in (reverse hs)))
            (loop (cons l hs)))))))

;; The body of a response: by Content-Length, by chunks, or to the end
;; of a connection that closes.
(define (read-body in headers)
  (define (header name)
    (for/first ([h (in-list headers)]
                #:when (regexp-match? (pregexp (format "(?i:^~a:)" name)) h))
      (string-trim (substring h (add1 (index-of (string->list h) #\:))))))
  (define length (let ([v (header "Content-Length")]) (and v (string->number v))))
  (define chunked? (let ([v (header "Transfer-Encoding")]) (and v (regexp-match? #px"chunked" v))))
  (cond [chunked?
         (with-output-to-bytes
          (lambda ()
            (let loop ()
              (define l (read-line in 'any))
              (define n (and (string? l) (string->number (car (string-split l ";")) 16)))
              (when (and n (> n 0))
                (write-bytes (read-bytes* in n))
                (read-line in 'any)
                (loop)))))]
        [length (or (read-bytes* in length) #"")]
        [else (or (port->bytes in) #"")]))

;; One plain request to a loopback server: an app backend. The same
;; answer shape as https-request.
(define (http-request method host port path headers [body #f] [timeout 60])
  (define cust (make-custodian))
  (define timer
    (thread (lambda ()
              (sleep timeout)
              (with-handlers ([exn:fail? void]) (custodian-shutdown-all cust)))))
  (with-handlers ([exn:fail? (lambda (_) (list 0 '() #""))])
    (parameterize ([current-custodian cust])
      (define-values (in out) (tcp-connect host port))
      (define body-bytes (if (bytes? body) body (if (string? body) (string->bytes/utf-8 body) #"")))
      (fprintf out "~a ~a HTTP/1.1\r\n~aContent-Length: ~a\r\nConnection: close\r\n~a\r\n"
               method path
               (if (for/or ([k (in-hash-keys headers)]) (string-ci=? k "Host")) "" (format "Host: ~a:~a\r\n" host port))
               (bytes-length body-bytes)
               (apply string-append
                      (for/list ([(k v) (in-hash headers)])
                        (format "~a: ~a\r\n" k v))))
      (when (> (bytes-length body-bytes) 0) (write-bytes body-bytes out))
      (flush-output out)
      (define status-line (read-line in 'any))
      (unless (string? status-line) (error 'http-request "no response"))
      (define status (string->number (second (string-split status-line))))
      (let loop ([hs '()])
        (define l (read-line in 'any))
        (if (or (eof-object? l) (string=? l ""))
            (let ([headers (reverse hs)])
              (define body (read-body in headers))
              (close-input-port in) (close-output-port out)
              (list status headers body))
            (loop (cons l hs)))))))

(define (read-bytes* in n)
  (define b (make-bytes n))
  (define got (read-bytes! b in 0 n))
  (if (and got (= got n)) b (subbytes b 0 (or got 0))))

;; ---------- JSON ------------------------------------------------------------------------------

;; Core values carry string keys; JSON wants symbol keys. Encodes any
;; hash, at any depth, with either.
(define (json-encode v)
  (define (symbols x)
    (cond [(hash? x) (for/hasheq ([(k y) (in-hash x)]) (values (if (string? k) (string->symbol k) k) (symbols y)))]
          [(list? x) (map symbols x)]
          [(pair? x) (map symbols x)]
          [else x]))
  (jsexpr->string (symbols v)))

;; ---------- WebSocket frames (pure, so they can be tested) ------------------------

;; One frame with FIN set. Client frames are masked; the mask is
;; random, as RFC 6455 asks.
(define (ws-frame-encode opcode payload [mask? #t])
  (define n (bytes-length payload))
  (define head
    (bytes-append
     (bytes (bitwise-ior #x80 opcode))
     (cond [(< n 126) (bytes (if mask? (bitwise-ior #x80 n) n))]
           [(< n 65536)
            (bytes-append (bytes (if mask? (bitwise-ior #x80 126) 126))
                          (integer->integer-bytes n 2 #f #t))]
           [else
            (bytes-append (bytes (if mask? (bitwise-ior #x80 127) 127))
                          (integer->integer-bytes n 8 #f #t))])))
  (if mask?
      (let* ([key (list->bytes (for/list ([_ 4]) (random 256)))]
             [masked (make-bytes n)])
        (for ([i (in-range n)])
          (bytes-set! masked i (bitwise-xor (bytes-ref payload i) (bytes-ref key (bitwise-and i 3)))))
        (bytes-append head key masked))
      (bytes-append head payload)))

;; The frames of a buffer: (list (list fin opcode payload) ... rest-bytes).
;; Masked frames (from a server that does not follow the rules) are
;; unmasked; control frames may be interleaved and are returned as they
;; come.
(define (ws-frame-decode buf)
  (let loop ([pos 0] [out '()])
    (if (or (>= pos (bytes-length buf)) (< (bytes-length buf) (+ pos 2)))
        (list (reverse out) (subbytes buf pos))
        (let* ([b0 (bytes-ref buf pos)]
               [b1 (bytes-ref buf (add1 pos))]
               [fin? (bitwise-and b0 #x80)]
               [opcode (bitwise-and b0 #x0f)]
               [masked? (bitwise-and b1 #x80)]
               [len0 (bitwise-and b1 #x7f)])
          (define-values (len len-bytes)
            (cond [(< len0 126) (values len0 0)]
                  [(= len0 126) (values (integer-bytes->integer buf #f #t (+ pos 2) (+ pos 4)) 2)]
                  [else (values (integer-bytes->integer buf #f #t (+ pos 2) (+ pos 10)) 8)]))
          (define mask-len (if masked? 4 0))
          (define start (+ pos 2 len-bytes mask-len))
          (define end (+ start len))
          (if (< (bytes-length buf) end)
              (list (reverse out) (subbytes buf pos))
              (let ([payload (subbytes buf start end)])
                (when masked?
                  (define key (subbytes buf (+ pos 2 len-bytes) (+ pos 2 len-bytes 4)))
                  (for ([i (in-range len)])
                    (bytes-set! payload i (bitwise-xor (bytes-ref payload i) (bytes-ref key (bitwise-and i 3))))))
                (loop end (cons (list fin? opcode payload) out))))))))

;; The accept a server must answer to a key.
(define (ws-accept-key key)
  (bytes->string/latin-1
   (base64-encode (call-with-input-bytes
                   (string->bytes/latin-1 (string-append key "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"))
                   sha1-bytes) #"")))

;; ---------- WebSocket client ----------------------------------------------------

(struct ws (in out))

(define (ws-connect url extra-headers)
  "Opens wss://host[:port]/path. Answers a ws value."
  (define m (regexp-match #px"^wss?://([^/:]+)(?::(\\d+))?(/.*)?$" url))
  (unless m (raise-argument-error 'ws-connect "wss url" url))
  (define host (second m))
  (define port (or (and (third m) (string->number (third m))) 443))
  (define path (or (fourth m) "/"))
  (define-values (in out) (ssl-connect host port))
  (define key (bytes->string/latin-1 (base64-encode (list->bytes (for/list ([_ 16]) (random 256))) #"")))
  (fprintf out "GET ~a HTTP/1.1\r\nHost: ~a\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: ~a\r\nSec-WebSocket-Version: 13\r\n~a\r\n"
           path host key
           (apply string-append (for/list ([(k v) (in-hash extra-headers)]) (format "~a: ~a\r\n" k v))))
  (flush-output out)
  (define line (read-line in 'any))
  (unless (and (string? line) (regexp-match? #px"^HTTP/1\\.1 101" line))
    (close-input-port in) (close-output-port out)
    (error 'ws-connect "handshake refused: ~a" line))
  (define accept
    (let loop ()
      (define l (read-line in 'any))
      (cond
        [(eof-object? l) #f]
        [(string=? l "") #f]
        [(regexp-match? #px"(?i:^Sec-WebSocket-Accept:\\s*(\\S+))" l) (second (regexp-match #px"(?i:^Sec-WebSocket-Accept:\\s*(\\S+))" l))]
        [else (loop)])))
  (unless (equal? accept (ws-accept-key key))
    (close-input-port in) (close-output-port out)
    (error 'ws-connect "bad Sec-WebSocket-Accept: ~a" accept))
  (ws in out))

(define (ws-send! w payload [binary? #t])
  (write-bytes (ws-frame-encode (if binary? #x2 #x1) payload #t) (ws-out w))
  (flush-output (ws-out w)))

(define (ws-close! w)
  (with-handlers ([exn:fail? void]) (ws-send! w #"" #t))
  (with-handlers ([exn:fail? void]) (close-output-port (ws-out w)))
  (with-handlers ([exn:fail? void]) (close-input-port (ws-in w))))

;; One whole message: (values 'binary|'text|'close payload). Fragments are
;; joined; a ping is answered here and never returned; a close is returned
;; once.
(define (ws-recv w)
  (define buffer (make-bytes 0))
  (define pending '())
  (define (fill!)
    (define more (make-bytes 65536))
    (define got (read-bytes! more (ws-in w) 0 65536))
    (when (or (eof-object? got) (<= got 0)) (error 'ws-recv "connection closed"))
    (set! buffer (bytes-append buffer (subbytes more 0 got))))
  (define (next-frame!)
    (let pull ()
      (define r (ws-frame-decode buffer))
      (set! buffer (cadr r))
      (if (null? (car r))
          (begin (fill!) (pull))
          (set! pending (car r))))
    (begin0 (car pending) (set! pending (cdr pending))))
  (let loop ([opcode #f] [parts '()])
    (define f (next-frame!))
    (define fin? (not (= 0 (car f))))
    (define op (cadr f))
    (define payload (caddr f))
    (cond
      [(= op #x9) (ws-send! w payload #t) (loop opcode parts)]   ; ping → pong
      [(= op #xA) (loop opcode parts)]                            ; pong
      [(= op #x8) (values 'close payload)]
      [(= op #x0)                                                 ; continuation
       (if (and fin? opcode)
           (values (if (= opcode #x1) 'text 'binary) (apply bytes-append (reverse (cons payload parts))))
           (loop opcode (cons payload parts)))]
      [else
       (if fin?
           (values (if (= op #x1) 'text 'binary) payload)
           (loop op (list payload)))])))
