#lang racket/base
;; A trusted local adapter owns provider credentials. No prompt becomes executable.
(require json net/base64 racket/list racket/match racket/port racket/string "../core/net.rkt")
(provide complete adapter?)
(define field hash-ref)
(define (adapter? adapter)
  (or (and (exact-integer? adapter) (<= 1 adapter 65535))
      (and (list? adapter) (pair? adapter) (andmap non-empty-string? adapter)
           (absolute-path? (car adapter)) (member "{model}" (cdr adapter)) #t)))
(define (via-cli argv model body)
  (define-values (proc out in err)
    (apply subprocess #f #f #f (car argv)
           (for/list ([arg (cdr argv)]) (if (equal? arg "{model}") model arg))))
  (define buf (open-output-bytes))
  (define reader (thread (lambda () (copy-port out buf))))
  (define drain (thread (lambda () (copy-port err (open-output-nowhere)))))
  (define writer (thread (lambda () (dynamic-wind void (lambda () (write-json body in))
                                                 (lambda () (close-output-port in))))))
  (unless (sync/timeout 180 proc) (subprocess-kill proc #t))
  (subprocess-wait proc)
  (thread-wait reader) (thread-wait drain) (thread-wait writer)
  (close-input-port out) (close-input-port err)
  (unless (zero? (subprocess-status proc)) (error 'delivery "模型 CLI 运行失败，未切换模型"))
  (bytes->jsexpr (get-output-bytes buf)))

(define (complete port model system prompt images)
  (define content
    (if (null? images) prompt
        (cons (hasheq 'type "text" 'text prompt)
              (for/list ([img images])
                (hasheq 'type "image_url" 'image_url
                        (hasheq 'url (string-append "data:image/png;base64,"
                                                   (bytes->string/utf-8 (base64-encode img #"")))))))))
  (define body
    (hasheq 'model model 'stream #f
            'messages (list (hasheq 'role "system" 'content system)
                            (hasheq 'role "user" 'content content))))
  (if (list? port) (via-cli port model body)
      (match (http-request "POST" "127.0.0.1" port "/v1/chat/completions"
                       (hash "Content-Type" "application/json") (jsexpr->bytes body) 180)
    [(list 200 _ bs)
     (define reply (bytes->jsexpr bs))
     (string->jsexpr (field (field (car (field reply 'choices)) 'message) 'content))]
    [_ (error 'delivery "模型网关未响应，检查成员配置或额度。未切换模型。")])))
