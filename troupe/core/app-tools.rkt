#lang racket/base

;; Calling an application's tool. The app says what it offers in its
;; troupe.json (app-manifest); Troupe checks the agent's arguments
;; against that schema before the backend sees them, starts the
;; backend if it is not running (app-backends), posts the call to the
;; backend's endpoint with the app's token and reads the answer the
;; backend owes: JSON with a `text` for the agent, and optionally
;; `structuredContent` and a `card` for the page.
;;
;; A card is data the page draws, never HTML the app supplies: Troupe
;; decides how it looks.

(require json
         racket/format
         racket/list
         racket/string
         "net.rkt"
         (only-in "apps.rkt" application-id application-name application-source-path string-keys)
         (only-in "app-manifest.rkt" app-manifest-tools app-tool-name app-tool-input-schema app-tool-endpoint read-manifest validate-arguments)
         (only-in "app-backends.rkt" backend-ensure-running! backend-state-status backend-state-port backend-state-error app-token!))

(provide call-app-tool!
         max-text-bytes
         max-card-bytes)

(define max-text-bytes (* 32 1024))
(define max-card-bytes (* 4 1024))

;; Calls one tool of an application. Raises exn:fail with the reason
;; when the tool does not exist, the arguments do not match, the
;; backend cannot run or does not answer as it owes.
(define (call-app-tool! a tool-name arguments [card-id ""] [session-id ""])
  (define dir (application-source-path a))
  (define tool
    (for/first ([t (in-list (app-manifest-tools (read-manifest dir)))]
                #:when (string=? (app-tool-name t) tool-name))
      t))
  (unless tool (error 'apps.call "~a offers no tool named ~a" (application-name a) tool-name))
  (define problem (validate-arguments (app-tool-input-schema tool) arguments))
  (when problem (error 'apps.call problem))
  (define st (backend-ensure-running! (application-id a) dir))
  (unless (string=? (backend-state-status st) "running")
    (error 'apps.call "the backend of ~a is not running: ~a" (application-name a) (backend-state-error st)))
  (define body
    (json-encode (hash "tool" tool-name "arguments" arguments "card_id" card-id "session_id" session-id)))
  (define answer
    (http-request "POST" "127.0.0.1" (backend-state-port st) (app-tool-endpoint tool)
                  (hash "Content-Type" "application/json"
                        "X-Troupe-App-Token" (app-token! (application-id a)))
                  body 60))
  (define status (first answer))
  (define text (bytes->string/utf-8 (third answer)))
  (cond [(zero? status) (error 'apps.call "~a did not answer within 60 s" (application-name a))]
        [(>= status 400) (error 'apps.call "~a answered ~a: ~a" (application-name a) status (first-line text))]
        [else (parse-answer a tool-name status text)]))

(define (first-line s)
  (if (regexp-match? #px"\n" s) (car (regexp-split #px"\n" s)) s))

;; The answer a backend owes: {"text": "...", "structuredContent"?: {...}, "card"?: {...}}.
(define (parse-answer a tool-name status text)
  (define parsed (with-handlers ([exn:fail? (lambda (_) #f)]) (string->jsexpr text)))
  (unless (hash? parsed) (error 'apps.call "~a answered ~a without JSON" (application-name a) status))
  (define v (string-keys parsed))
  (define t (hash-ref v "text" #f))
  (unless (string? t) (error 'apps.call "~a answered without a text" (application-name a)))
  (when (> (bytes-length (string->bytes/utf-8 t)) max-text-bytes)
    (error 'apps.call "~a answered with more than ~a bytes of text" (application-name a) max-text-bytes))
  (define structured (hash-ref v "structuredContent" #f))
  (define card (hash-ref v "card" #f))
  (when (and card (not (hash? card))) (error 'apps.call "~a answered with a card that is not an object" (application-name a)))
  (when (and card (> (bytes-length (string->bytes/utf-8 (json-encode card))) max-card-bytes))
    (error 'apps.call "~a answered with a card larger than ~a bytes" (application-name a) max-card-bytes))
  (apply hash
         (append (list "app" (application-id a) "tool" tool-name "text" t)
                 (if (hash? structured) (list "structuredContent" structured) '())
                 (if (hash? card) (list "card" card) '()))))
