#lang racket/base

;; The Lark (Feishu) channel: the owner's agents answer in the chat
;; tool they already use. One outbound WebSocket long connection carries
;; the events, so no public address or callback is needed; replies go
;; out over the REST API. The wire format of the long connection is
;; protobuf frames the official SDKs carry internally; the codec here
;; covers the fields those frames use.
;;
;;   troupe-core/lark.rkt     this file: codec, event parsing, the loop
;;   settings.json            lark.appId / lark.appSecret / lark.agent /
;;                            lark.owner (the open_id bound on first contact)
;;
;; Who may talk: the first person to write to the bot in a private chat
;; becomes the owner and is bound; in groups only the owner gets answers,
;; and only when the bot is mentioned. The Channels page can unbind.

(require json
         racket/bytes
         racket/file
         racket/format
         racket/list
         racket/match
         racket/port
         racket/string
         (only-in "history.rkt" history-rename! history-title current-history-dir)
         (only-in "agents.rkt" agent-id agent-engine agent-instructions agent-name
                  agent-model agent-skills load-agents default-agents)
         (only-in "settings.rkt" setting-ref setting-set!)
         (only-in "chat.rkt" chat-turn! chat-answer!)
         "net.rkt")

(provide lark-frame-encode
         lark-frame-decode
         lark-event-inbound
         lark-decide
         lark-text-of
         lark-status
         lark-reload!
         lark-unbind!
         lark-configure!
         lark-handle!
         lark-agents
         current-lark-host
         current-lark-turn
         current-lark-reply)

;; The turn runner: (agent-id conversation text on-question) -> a hash
;; with the reply under 'text. The desktop uses the default built on
;; chat-turn!; tests install their own.
(define (lark-default-turn agent-id conversation text on-question)
  (define all (or (load-agents) (default-agents)))
  (define m (or (for/first ([m (in-list all)] #:when (equal? (agent-id m) agent-id)) m) (first all)))
  (define reply "")
  (define result (chat-turn! (agent-engine m) conversation text
                             (lambda (piece) (set! reply (string-append reply piece)))
                             on-question #f (agent-instructions m) (agent-id m)
                             (agent-model m) (agent-skills m)))
  (hash 'text reply 'stopReason (hash-ref result 'stopReason "")))

(define current-lark-turn (make-parameter lark-default-turn))

(define current-lark-host (make-parameter "open.feishu.cn"))

;; ---------- protobuf frames -------------------------------------------------------

(define (pb-varint n)
  (with-output-to-bytes
   (lambda ()
     (let loop ([n n])
       (define rest (arithmetic-shift n -7))
       (define low (bitwise-and n #x7f))
       (if (zero? rest)
           (write-byte low)
           (begin (write-byte (bitwise-ior #x80 low)) (loop rest)))))))

;; A length-delimited field: tag, varint length, bytes.
(define (pb-bytes field payload)
  (bytes-append (bytes (+ (* 8 field) 2)) (pb-varint (bytes-length payload)) payload))

(define (pb-varint-field field n)
  (bytes-append (bytes (* 8 field)) (pb-varint n)))

;; Decodes one varint at offset; answers (value next-offset).
(define (pb-varint-at buf offset)
  (let loop ([i offset] [shift 0] [value 0])
    (if (>= i (bytes-length buf))
        (error 'pb "truncated varint")
        (let* ([b (bytes-ref buf i)]
               [value (+ value (arithmetic-shift (bitwise-and b #x7f) shift))])
          (if (zero? (bitwise-and b #x80)) (values value (add1 i)) (loop (add1 i) (+ shift 7) value))))))

;; The frames as values: (hash 'seq 'log 'service 'method 'headers payload
;; 'payload-encoding 'payload-type). Headers are an association list so
;; the order survives a round trip.
(define (lark-frame-encode f)
  (define headers (hash-ref f 'headers '()))
  (bytes-append
   (pb-varint-field 1 (hash-ref f 'seq 0))
   (pb-varint-field 2 (hash-ref f 'log 0))
   (pb-varint-field 3 (hash-ref f 'service 0))
   (pb-varint-field 4 (hash-ref f 'method 0))
   (apply bytes-append
          (for/list ([h (in-list headers)])
            (pb-bytes 5 (bytes-append (pb-bytes 1 (string->bytes/utf-8 (car h)))
                                      (pb-bytes 2 (string->bytes/utf-8 (cdr h)))))))
   (let ([payload (hash-ref f 'payload #f)])
     (if payload (pb-bytes 8 payload) #""))))

;; The bytes of one frame; #f when the buffer does not parse as one.
(define (lark-frame-decode buf)
  (with-handlers ([exn:fail? (lambda (_) #f)])
    (let loop ([pos 0] [f (hash 'headers '())])
      (if (>= pos (bytes-length buf))
          f
          (let-values ([(tag pos) (pb-varint-at buf pos)])
            (define field (arithmetic-shift tag -3))
            (define wire (bitwise-and tag #x7))
            (cond
              [(= wire 0)
               (let-values ([(v pos2) (pb-varint-at buf pos)])
                 (loop pos2 (cond [(= field 1) (hash-set f 'seq v)]
                                  [(= field 2) (hash-set f 'log v)]
                                  [(= field 3) (hash-set f 'service v)]
                                  [(= field 4) (hash-set f 'method v)]
                                  [else f])))]
              [(= wire 2)
               (let-values ([(len pos2) (pb-varint-at buf pos)])
                 (define payload (subbytes buf pos2 (+ pos2 len)))
                 (loop (+ pos2 len)
                       (cond [(= field 5) (hash-set f 'headers (append (hash-ref f 'headers '()) (list (header-decode payload))))]
                             [(= field 6) (hash-set f 'payload-encoding (bytes->string/utf-8 payload))]
                             [(= field 7) (hash-set f 'payload-type (bytes->string/utf-8 payload))]
                             [(= field 8) (hash-set f 'payload payload)]
                             [(= field 9) (hash-set f 'log-new (bytes->string/utf-8 payload))]
                             [else f])))]
              [(= wire 5) (loop (+ pos 4) f)]
              [(= wire 1) (loop (+ pos 8) f)]
              [else (error 'pb "bad wire type")]))))))

;; One Header message: key (1) and value (2).
(define (header-decode buf)
  (let loop ([pos 0] [k ""] [v ""])
    (if (>= pos (bytes-length buf))
        (cons k v)
        (let-values ([(tag pos) (pb-varint-at buf pos)])
          (let-values ([(len pos2) (pb-varint-at buf pos)])
            (define payload (subbytes buf pos2 (+ pos2 len)))
            (loop (+ pos2 len) (if (= (arithmetic-shift tag -3) 1) (bytes->string/utf-8 payload) k)
                  (if (= (arithmetic-shift tag -3) 2) (bytes->string/utf-8 payload) v)))))))

;; ---------- events ---------------------------------------------------------------

;; The event payload as one value: event-id, sender open_id, chat id and
;; type, message id, root id, text, mentions. Answers #f for anything
;; that is not a message a user sent.
(define (lark-event-inbound payload)
  (define j (with-handlers ([exn:fail? (lambda (_) #f)]) (string->jsexpr (bytes->string/utf-8 payload))))
  (define header (and (hash? j) (hash-ref j 'header (hasheq))))
  (define event (and (hash? j) (hash-ref j 'event (hasheq))))
  (and (hash? event)
       (equal? (hash-ref header 'event_type #f) "im.message.receive_v1")
       ;; sender_type sits under sender in the message event; the
       ;; event-level spelling is accepted too.
       (equal? (or (hash-ref (hash-ref event 'sender (hasheq)) 'sender_type #f)
                  (hash-ref event 'sender_type #f)) "user")
       (let* ([message (hash-ref event 'message (hasheq))]
              [content (hash-ref message 'content "")]
              [type (hash-ref message 'msg_type "")]
              [text (lark-text-of type content)]
              [mentions (hash-ref message 'mentions '())])
         (hash 'event-id (hash-ref header 'event_id "")
               'sender (hash-ref (hash-ref (hash-ref event 'sender (hasheq)) 'sender_id (hasheq)) 'open_id "")
               'chat (hash-ref message 'chat_id "")
               'chat-type (hash-ref message 'chat_type "")
               'message-id (hash-ref message 'message_id "")
               'root-id (hash-ref message 'root_id "")
               'type type
               'text text
               'mentions (map (lambda (m) (hash-ref (hash-ref m 'id (hasheq)) 'open_id "")) (if (list? mentions) mentions '()))))))

;; The text of a text or post message; placeholders such as @_user_1 go.
;; Answers #f for images, files and audio, which this version cannot read.
(define (lark-text-of type content)
  (define clean (lambda (s) (string-trim (regexp-replace* #px"\\s*@_user_\\d+" s ""))))
  (with-handlers ([exn:fail? (lambda (_) #f)])
    (cond
      [(equal? type "text")
       (clean (hash-ref (string->jsexpr content) 'text ""))]
      [(equal? type "post")
       (define post (hash-ref (string->jsexpr content) 'zh_cn (hasheq)))
       (clean (apply string-append
                     (for*/list ([row (in-list (hash-ref post 'content '()))]
                                 [seg (in-list row)]
                                 #:when (equal? (hash-ref seg 'tag "") "text"))
                       (hash-ref seg 'text ""))))]
      [else #f])))

;; What to do with an inbound message. Answers one of:
;;   (unsupported)        an image, file or audio the version cannot read
;;   (not-mentioned)       a group message that does not name the bot
;;   (stranger)           someone other than the bound owner
;;   (busy)               the conversation is still answering the last one
;;   (turn text)          start a turn
;;   (answer option-id)   an answer to an open question
;; The bot's open_id is #f when the bot info could not be fetched; a group
;; message with any mention is then taken as naming the bot.
(define (lark-decide inbound owner bot-open-id running? pending)
  (define text (hash-ref inbound 'text #f))
  (define sender (hash-ref inbound 'sender ""))
  (define group? (equal? (hash-ref inbound 'chat-type "") "group"))
  (cond
    [(not text) '(unsupported)]
    [(and group?
          (not (for/or ([m (in-list (hash-ref inbound 'mentions '()))])
                 (or (not bot-open-id) (string=? m bot-open-id)))))
     '(not-mentioned)]
    [(and (string? owner) (non-empty-string? owner) (not (string=? sender owner))) '(stranger)]
    [else
     (define trimmed (string-trim text))
     (cond
       [(and pending (regexp-match? #px"^\\d{1,2}$" trimmed))
        (define n (string->number trimmed))
        (define options (hash-ref pending 'options '()))
        (list 'answer (if (<= 1 n (length options)) (hash-ref (list-ref options (sub1 n)) 'optionId "") ""))]
       [running? '(busy)]
       [else (list 'turn trimmed)])]))

;; ---------- the live channel ----------------------------------------------------

(define lark-thread (box #f))
(define lark-socket (box #f))
(define lark-state-box (box (hash 'state "off" 'message "")))
(define lark-token (box #f))          ; (token expires-at)
(define lark-bot-open-id (box #f))
(define lark-pending (make-hash))      ; conversation -> question
(define lark-running (make-hash))     ; conversation -> thread
(define lark-seen (make-hash))         ; event-id -> #t, bounded
(define lark-seen-order (box '()))

(define (lark-agents) (map (lambda (m) (hash 'id (agent-id m) 'name (agent-name m))) (or (load-agents) (default-agents))))

(define (lark-agent)
  (define all (or (load-agents) (default-agents)))
  (define wanted (setting-ref "lark.agent" #f))
  (or (for/first ([m (in-list all)] #:when (equal? (agent-id m) wanted)) m) (first all)))

(define (lark-set-state! state [message ""])
  (set-box! lark-state-box (hash 'state state 'message message)))

(define (lark-status)
  (define s (unbox lark-state-box))
  (hash 'state (hash-ref s 'state)
        'message (hash-ref s 'message)
        'enabled (and (setting-ref "lark.enabled" #f) #t)
        'appId (setting-ref "lark.appId" "")
        'agent (agent-id (lark-agent))
        'owner (setting-ref "lark.owner" "")
        'botName (setting-ref "lark.botName" "")
        'agents (lark-agents)))

;; Stores what the Channels page edits and brings the channel to the
;; state it asks for: on with credentials, off otherwise.
(define (lark-configure! app-id app-secret agent-id enabled)
  (setting-set! "lark.appId" (string-trim app-id))
  (setting-set! "lark.appSecret" (string-trim app-secret))
  (when (non-empty-string? agent-id) (setting-set! "lark.agent" agent-id))
  (setting-set! "lark.enabled" (and enabled #t))
  (lark-reload!))

(define (lark-unbind!)
  (setting-set! "lark.owner" "")
  (lark-status))

;; Stops the channel and starts it again when it is enabled and has
;; its credentials; otherwise it stays off.
(define (lark-reload!)
  (define th (unbox lark-thread))
  (when th
    (with-handlers ([exn:fail? void]) (kill-thread th))
    (define w (unbox lark-socket))
    (when w (with-handlers ([exn:fail? void]) (ws-close! w)))
    (set-box! lark-thread #f)
    (set-box! lark-socket #f))
  (hash-clear! lark-pending)
  (hash-clear! lark-running)
  (define app-id (setting-ref "lark.appId" ""))
  (define secret (setting-ref "lark.appSecret" ""))
  (cond
    [(not (setting-ref "lark.enabled" #f)) (lark-set-state! "off")]
    [(or (string=? app-id "") (string=? secret "")) (lark-set-state! "error" "app id or secret missing")]
    [else (lark-set-state! "connecting")
          (set-box! lark-thread (thread lark-run!))]))

;; ---------- Lark REST ---------------------------------------------------------------

(define (lark-tenant-token!)
  (define cached (unbox lark-token))
  (if (and cached (> (cdr cached) (current-seconds)))
      (car cached)
      (let* ([r (https-request "POST" (current-lark-host) "/open-apis/auth/v3/tenant_access_token/internal"
                               (hash "Content-Type" "application/json; charset=utf-8")
                               (jsexpr->string (hash "app_id" (setting-ref "lark.appId" "") "app_secret" (setting-ref "lark.appSecret" ""))))])
        (define j (string->jsexpr (bytes->string/utf-8 (caddr r))))
        (unless (and (= (car r) 200) (equal? (hash-ref j 'code -1) 0))
          (error 'lark "token refused: ~a" (hash-ref j 'msg "")))
        (define token (hash-ref j 'tenant_access_token ""))
        (set-box! lark-token (cons token (+ (current-seconds) (- (hash-ref j 'expire 7200) 120))))
        token)))

;; One REST call with the tenant token; answers the decoded body. A
;; token the platform calls expired is renewed and the call repeated once.
(define (lark-api! method path body [retry? #t])
  (define headers (hash "Content-Type" "application/json; charset=utf-8"
                        "Authorization" (string-append "Bearer " (lark-tenant-token!))))
  (define r (https-request method (current-lark-host) path headers (and body (jsexpr->string body))))
  (define status (car r))
  (define j (with-handlers ([exn:fail? (lambda (_) (hasheq))]) (string->jsexpr (bytes->string/utf-8 (caddr r)))))
  (if (and (or (= status 401) (equal? (hash-ref j 'code #f) 99991663)) retry?)
      (begin (set-box! lark-token #f) (lark-api! method path body #f))
      j))

(define (lark-bot-info!)
  (define j (lark-api! "GET" "/open-apis/bot/v3/info" #f))
  (define bot (hash-ref j 'bot (hasheq)))
  (set-box! lark-bot-open-id (hash-ref bot 'open_id #f))
  (define name (hash-ref bot 'app_name ""))
  (when (non-empty-string? name) (setting-set! "lark.botName" name)))

(define (lark-ws-endpoint!)
  (define r (https-request "POST" (current-lark-host) "/callback/ws/endpoint"
                           (hash "Content-Type" "application/json; charset=utf-8" "locale" "zh")
                           (jsexpr->string (hash "AppID" (setting-ref "lark.appId" "")
                                                 "AppSecret" (setting-ref "lark.appSecret" "")))))
  (define j (string->jsexpr (bytes->string/utf-8 (caddr r))))
  (unless (and (= (car r) 200) (equal? (hash-ref j 'code -1) 0))
    (error 'lark "endpoint refused: ~a ~a" (car r) (hash-ref j 'msg "")))
  (hash-ref (hash-ref j 'data (hasheq)) 'URL ""))

;; Where a reply goes: the live channel posts to Lark; tests keep
;; theirs. (message-id text) -> anything.
(define current-lark-reply (make-parameter #f))

(define (lark-reply! message-id text)
  (define sink (current-lark-reply))
  (if sink
      (sink message-id text)
      (lark-post-reply! message-id text)))

(define (lark-post-reply! message-id text)
  (define content (jsexpr->string (hash "text" text)))
  (define j (lark-api! "POST" (string-append "/open-apis/im/v1/messages/" message-id "/reply")
                       (hash "content" content "msg_type" "text")))
  (unless (equal? (hash-ref j 'code -1) 0)
    (error 'lark "reply refused: ~a" (hash-ref j 'msg ""))))

;; ---------- the long connection ----------------------------------------------------

(define (lark-ping-frame service-id)
  (lark-frame-encode (hash 'method 0 'service service-id 'headers (list (cons "type" "ping")))))

(define (lark-ack-frame frame)
  (lark-frame-encode (hash 'seq (hash-ref frame 'seq 0)
                           'log (hash-ref frame 'log 0)
                           'service (hash-ref frame 'service 0)
                           'method (hash-ref frame 'method 0)
                           'headers (append (hash-ref frame 'headers '())
                                            (list (cons "biz_rt" "0") (cons "type" "event")))
                           'payload (string->bytes/utf-8 "{\"code\":200}"))))

;; One connection: ping, read, ack, hand each event to a turn thread.
;; Answers when the socket closes or a read fails.
(define (lark-serve-socket! w ping-interval service-id)
  (define last-received (box (current-seconds)))
  (define fragments (make-hash))       ; message-id -> (vector sum pieces)
  (define (tick!)
    (sleep ping-interval)
    (with-handlers ([exn:fail? void]) (ws-send! w (lark-ping-frame service-id) #t))
    (when (> (current-seconds) (+ (unbox last-received) (* 2 ping-interval) 5))
      (with-handlers ([exn:fail? void]) (ws-close! w)))
    (tick!))
  (define pinger (thread tick!))
  (define (pong-config! frame)
    (with-handlers ([exn:fail? void])
      (define conf (string->jsexpr (bytes->string/utf-8 (hash-ref frame 'payload #""))))
      (define p (hash-ref conf 'PingInterval #f))
      (when (and (integer? p) (>= p 10)) (set! ping-interval p))))
  (define (data! frame)
    (define headers (hash-ref frame 'headers '()))
    (define msg-id (header-ref headers "message_id"))
    (define sum (or (string->number (header-ref headers "sum") 10) 1))
    (define seq (or (string->number (header-ref headers "seq") 10) 0))
    (define payload-bytes (lark-combine! fragments msg-id sum seq (hash-ref frame 'payload #"")))
    (ws-send! w (lark-ack-frame frame) #t)
    (define inbound (and payload-bytes (lark-event-inbound payload-bytes)))
    (define id (and inbound (hash-ref inbound 'event-id "")))
    (when (and inbound id (not (hash-ref lark-seen id #f)))
      (remember-seen! id)
      (thread (lambda ()
                (with-handlers ([exn:fail? log-error]) (lark-handle! inbound))))))
  (with-handlers ([exn:fail? void])
    (ws-send! w (lark-ping-frame service-id) #t)
    (let loop ()
      (define-values (kind payload) (ws-recv w))
      (when (eq? kind 'close) (error 'lark "server closed the connection"))
      (set-box! last-received (current-seconds))
      (define frame (lark-frame-decode payload))
      (when frame
        (if (= (hash-ref frame 'method 1) 0)
            (when (equal? (header-ref (hash-ref frame 'headers '()) "type") "pong") (pong-config! frame))
            (data! frame)))
      (loop)))
  (kill-thread pinger))

(define (header-ref headers key)
  (or (for/first ([h (in-list headers)] #:when (string=? (car h) key)) (cdr h)) ""))

(define (lark-combine! fragments msg-id sum seq payload)
  (cond
    [(or (string=? msg-id "") (<= sum 1)) payload]
    [else
     (define slot (hash-ref fragments msg-id (lambda () (make-vector sum #f))))
     (vector-set! slot seq payload)
     (if (for/and ([p (in-vector slot)]) p)
         (begin (hash-remove! fragments msg-id) (apply bytes-append (vector->list slot)))
         (begin (hash-set! fragments msg-id slot) #f))]))

(define (remember-seen! id)
  (hash-set! lark-seen id #t)
  (set-box! lark-seen-order (cons id (unbox lark-seen-order)))
  (when (> (length (unbox lark-seen-order)) 512)
    (define drop (last (unbox lark-seen-order)))
    (hash-remove! lark-seen drop)
    (set-box! lark-seen-order (drop-right (unbox lark-seen-order) 1))))

(define (log-error e) (eprintf "lark: ~a\n" (exn-message e)))

;; One event: decide, then answer or run a turn in this event's own
;; thread so the socket keeps reading.
(define (lark-handle! inbound)
  (define conversation
    (string-append "lark-" (hash-ref inbound 'chat "")
                   (if (non-empty-string? (hash-ref inbound 'root-id ""))
                       (string-append "-" (hash-ref inbound 'root-id ""))
                       (if (equal? (hash-ref inbound 'chat-type "") "group")
                           (string-append "-" (hash-ref inbound 'message-id ""))
                           ""))))
  (define owner (setting-ref "lark.owner" #f))
  (define sender (hash-ref inbound 'sender ""))
  ;; Bind the owner on the first private message.
  (when (and (equal? (hash-ref inbound 'chat-type "") "p2p") (not (non-empty-string? (or owner ""))))
    (setting-set! "lark.owner" sender)
    (set! owner sender))
  (define decision (lark-decide inbound owner (unbox lark-bot-open-id)
                                (let ([th (hash-ref lark-running conversation #f)]) (and th (thread-running? th)))
                                (hash-ref lark-pending conversation #f)))
  (match decision
    ['(unsupported)
     (lark-reply! (hash-ref inbound 'message-id "") "这个版本还看不了图片、文件或语音，请发文字。")]
    ['(stranger)
     (lark-reply! (hash-ref inbound 'message-id "") "这个智能体只服务它的主人。")]
    ['(busy)
     (lark-reply! (hash-ref inbound 'message-id "") "上一条还在处理，请稍等。")]
    [(list 'answer option-id)
     (if (string=? option-id "")
         (lark-reply! (hash-ref inbound 'message-id "") "请回复选项前的序号。")
         (begin (chat-answer! conversation option-id) (hash-remove! lark-pending conversation)))]
    [(list 'turn text)
     (unless (history-title conversation)
       (make-directory* (build-path (current-history-dir) conversation))
       (history-rename! conversation (if (equal? (hash-ref inbound 'chat-type "") "group") "飞书群" "飞书")))
     (define m (lark-agent))
     (unless m (error 'lark "no agent to answer"))
     (define th
       (thread (lambda ()
                 (define reply "")
                 (define result
                   (with-handlers ([exn:fail? (lambda (e) (lark-reply! (hash-ref inbound 'message-id "")
                                                                      (string-append "出错了：" (exn-message e)))
                                                      (hash 'stopReason "error"))])
                     ((current-lark-turn) (agent-id m) conversation text
                      (lambda (question)
                        (hash-set! lark-pending conversation question)
                        (lark-reply! (hash-ref inbound 'message-id "")
                                     (format "需要你确认：~a\n~a\n回复序号即可。"
                                             (hash-ref question 'title "")
                                             (string-join
                                              (for/list ([o (in-list (hash-ref question 'options '()))] [i (in-naturals 1)])
                                                (format "~a. ~a" i (hash-ref o 'name ""))) "\n")))))))
                 (set! reply (hash-ref result 'text ""))
                 (when (non-empty-string? reply)
                   (lark-reply! (hash-ref inbound 'message-id "") reply))
                 (hash-remove! lark-running conversation))))
     (hash-set! lark-running conversation th)]
    [_ (void)]))

;; ---------- the loop -------------------------------------------------------------

;; Connects, serves until the socket ends, waits, connects again. The
;; loop ends when the thread is killed by lark-reload!.
(define (lark-run!)
  (define backoff 5)
  (let loop ()
    (with-handlers ([exn:fail? (lambda (e)
                                 (lark-set-state! "error" (exn-message e))
                                 (sleep backoff))])
      (lark-bot-info!)
      (define endpoint (lark-ws-endpoint!))
      (define m (regexp-match #px"service_id=(\\d+)" endpoint))
      (define service-id (or (and m (string->number (cadr m))) 0))
      (define w (ws-connect endpoint (hash "User-Agent" "Troupe")))
      (set-box! lark-socket w)
      (lark-set-state! "online")
      (lark-serve-socket! w 120 service-id)
      (error 'lark "connection ended"))
    (loop)))
