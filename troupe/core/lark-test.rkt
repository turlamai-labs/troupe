#lang racket/base

(require rackunit
         json
         racket/file
         "../../troupe/core/lark.rkt"
         (only-in "../../troupe/core/history.rkt" current-history-dir)
         (only-in "../../troupe/core/settings.rkt" current-settings-file setting-set! setting-ref))

(define dir (make-temporary-file "troupe-lark-test~a" 'directory))
(parameterize ([current-history-dir dir]
                [current-settings-file (build-path dir "settings.json")])

  ;; A frame survives a round trip with its headers in order and its
  ;; payload byte for byte.
  (define frame (hash 'seq 7 'log 9 'service 42 'method 1
                      'headers (list (cons "type" "event") (cons "message_id" "m1") (cons "sum" "2"))
                      'payload (string->bytes/utf-8 "{\"hello\":1}")))
  (define back (lark-frame-decode (lark-frame-encode frame)))
  (check-equal? (hash-ref back 'seq) 7)
  (check-equal? (hash-ref back 'log) 9)
  (check-equal? (hash-ref back 'service) 42)
  (check-equal? (hash-ref back 'method) 1)
  (check-equal? (hash-ref back 'headers) (list (cons "type" "event") (cons "message_id" "m1") (cons "sum" "2")))
  (check-equal? (hash-ref back 'payload) (string->bytes/utf-8 "{\"hello\":1}"))
  ;; A ping frame carries only a method, a service and the type header.
  (define ping (lark-frame-decode (lark-frame-encode (hash 'method 0 'service 3 'headers (list (cons "type" "ping"))))))
  (check-equal? (hash-ref ping 'method) 0)
  (check-equal? (hash-ref ping 'headers) (list (cons "type" "ping")))
  (check-false (lark-frame-decode #"not a frame at all"))

  ;; An event of the v2 schema becomes an inbound value; anything else
  ;; answers #f.
  (define (event payload-json type)
    (string->bytes/utf-8
     (jsexpr->string
      (hasheq 'schema "2.0"
              'header (hasheq 'event_id "e1" 'event_type type 'token "t")
              'event payload-json))))
  (define message-event
    (hasheq 'sender (hasheq 'sender_id (hasheq 'open_id "ou_sender") 'sender_type "user")
            'message (hasheq 'message_id "om_1" 'root_id "" 'chat_id "oc_1" 'chat_type "p2p"
                              'msg_type "text" 'content "{\"text\":\"hi @_user_1 there\"}"
                              'mentions (list (hasheq 'key "@_user_1" 'id (hasheq 'open_id "ou_bot") 'name "Bot")))))
  (define inbound (lark-event-inbound (event message-event "im.message.receive_v1")))
  (check-equal? (hash-ref inbound 'event-id) "e1")
  (check-equal? (hash-ref inbound 'sender) "ou_sender")
  (check-equal? (hash-ref inbound 'chat) "oc_1")
  (check-equal? (hash-ref inbound 'text) "hi there")
  (check-equal? (hash-ref inbound 'mentions) '("ou_bot"))
  (check-false (lark-event-inbound (event message-event "im.chat.member.bot.added_v1")))
  (check-false (lark-event-inbound #"garbage"))

  ;; Text and post messages read as text; a picture cannot be read here.
  (check-equal? (lark-text-of "text" "{\"text\":\"  hello \"}") "hello")
  (check-equal? (lark-text-of "post"
                              "{\"zh_cn\":{\"title\":\"t\",\"content\":[[{\"tag\":\"text\",\"text\":\"a\"},{\"tag\":\"img\",\"image_key\":\"k\"}],[{\"tag\":\"text\",\"text\":\"b\"}]]}}")
                "ab")
  (check-false (lark-text-of "image" "{\"image_key\":\"k\"}"))

  ;; Who gets an answer.
  (check-equal? (lark-decide (hash-set inbound 'chat-type "group") "ou_sender" "ou_other_bot" #f #f) '(not-mentioned))
  (define mentioned (hash-set* inbound 'chat-type "group" 'text "do it"))
  (check-equal? (lark-decide mentioned "ou_sender" "ou_bot" #f #f) '(turn "do it"))
  (check-equal? (lark-decide mentioned "ou_other" "ou_bot" #f #f) '(stranger))
  (check-equal? (lark-decide mentioned "ou_sender" "ou_bot" #t #f) '(busy))
  (check-equal? (lark-decide (hash-set mentioned 'text "2") "ou_sender" "ou_bot" #f
                             (hash 'options (list (hash 'optionId "a") (hash 'optionId "b"))))
                '(answer "b"))
  (check-equal? (lark-decide (hash-set mentioned 'text "9") "ou_sender" "ou_bot" #f
                             (hash 'options (list (hash 'optionId "a"))))
                '(answer ""))

  ;; The whole path for one private message: the sender becomes the owner,
  ;; the member's turn runs and its reply goes back to the message.
  (define replies '())
  (define turns '())
  (parameterize ([current-lark-reply (lambda (id text) (set! replies (cons (list id text) replies)))]
                  [current-lark-turn (lambda (member-id conversation text on-question)
                                       (set! turns (cons (list member-id conversation text) turns))
                                       (hash 'text (string-append "pong: " text)))])
    (lark-handle! inbound)
    (let wait ([n 0])
      (when (and (< n 50) (null? replies)) (sleep 0.1) (wait (add1 n))))
    (check-equal? (setting-ref "lark.owner" #f) "ou_sender")
    (check-equal? turns (list (list (hash-ref (car (lark-members)) 'id) "lark-oc_1" "hi there")))
    (check-equal? replies (list (list "om_1" "pong: hi there")))
    ;; Someone else writes privately: refused, no turn.
    (define other (hash-set* inbound 'sender "ou_other" 'message-id "om_2"))
    (lark-handle! other)
    (check-equal? (length replies) 2)
    (check-equal? replies (list (list "om_2" "这个智能体只服务它的主人。") (list "om_1" "pong: hi there")))
    (check-equal? (length turns) 1))

  (check-equal? (lark-text-of "text" "{\"text\":\"x @_user_2\"}") "x"))
