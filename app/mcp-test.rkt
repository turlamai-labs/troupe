#lang racket/base

;; The MCP server over in-memory ports: initialize, list, call. Tools come
;; from the operation table; `chat` is withheld at the depth limit so a
;; member called by a member cannot keep the chain going forever.

(require json
         racket/file
         racket/port
         racket/string
         racket/list
         rackunit
         "../troupe/core/version.rkt"
         "mcp.rkt")

(define init "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{},\"clientInfo\":{\"name\":\"test\",\"version\":\"0\"}}}\n")
(define discover "{\"jsonrpc\":\"2.0\",\"id\":\"d1\",\"method\":\"server/discover\",\"params\":{\"_meta\":{\"io.modelcontextprotocol/protocolVersion\":\"2026-07-28\"}}}\n")
(define ready "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n")
(define list-msg "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/list\"}\n")

(define (exchange input [depth "0"])
  (putenv "TROUPE_DELEGATION_DEPTH" depth)
  (define out (open-output-string))
  (troupe-mcp-main #:in (open-input-string input) #:out out #:log (open-output-string))
  (map (lambda (line) (with-input-from-string line read-json))
       (filter (lambda (s) (not (string=? s ""))) (string-split (get-output-string out) "\n"))))

(define (tool-names replies)
  (map (lambda (t) (hash-ref t 'name))
       (hash-ref (hash-ref (list-ref replies (- (length replies) 1)) 'result) 'tools)))

(define (call-msg name args)
  (jsexpr->string (hasheq 'jsonrpc "2.0" 'id 3 'method "tools/call"
                          'params (hasheq 'name name 'arguments args))))

(define replies (exchange (string-append discover init ready list-msg)))
;; A modern client's probe is answered before the legacy handshake, with
;; the caching fields the 2026-07-28 revision requires.
(define discovered (hash-ref (first replies) 'result))
(check-equal? (hash-ref discovered 'supportedVersions) '("2026-07-28"))
(check-equal? (hash-ref discovered 'resultType) "complete")
(check-equal? (hash-ref discovered 'ttlMs) 0)
(check-equal? (hash-ref discovered 'cacheScope) "private")
(check-equal? (hash-ref (first replies) 'id) "d1")
(check-equal? (hash-ref (second replies) 'id) 1)
(define names (tool-names replies))
(check-false (member "troupe_chat" names) "the blocking chat stays with the CLI")
(check-not-false (member "troupe_chat_send" names))
(check-false (member "troupe_delivery_tick" names))
(check-false (member "troupe_delivery_message" names))
(check-not-false (member "troupe_agents_list" names))
(check-not-false (member "troupe_status" names))

;; A call through the table: status is a Reply-free record with the version.
(define status-replies (exchange (string-append init ready (call-msg "troupe_status" (hasheq)))))
(define text (hash-ref (first (hash-ref (hash-ref (second status-replies) 'result) 'content)) 'text))
(check-equal? (hash-ref (with-input-from-string text read-json) 'version) app-version)

;; Unknown tool is an error reply, not a crash.
(define unknown (exchange (string-append init ready (call-msg "nope" (hasheq)))))
(check-equal? (hash-ref (second unknown) 'error)
              (hasheq 'code -32602 'message "Invalid tool or arguments"))

;; Deep in a chain the delegating tool is not offered.
(define deep-names (tool-names (exchange (string-append init ready list-msg) "1")))
(check-false (member "troupe_chat_send" deep-names))
(check-not-false (member "troupe_status" deep-names))

;; A business error from an operation comes back as a tool error with the code.
(define missing (exchange (string-append init ready
                                         (call-msg "troupe_agents_get" (hasheq 'id "nobody")))))
(define result (hash-ref (second missing) 'result))
(check-true (hash-ref result 'isError))
(define payload (with-input-from-string (hash-ref (first (hash-ref result 'content)) 'text) read-json))
(check-equal? (hash-ref (hash-ref payload 'error) 'code) "not-found")
