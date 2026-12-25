#lang racket/base

;; The operation table: every use case Troupe exposes, once. The CLI and
;; the MCP server are thin adapters over this table (keel/cli,
;; mcp-stdio); the interfaces call the same handlers. Nothing in the
;; table knows which adapter called it.
;;
;;   troupe-cli --help              lists the operations
;;   troupe-cli status             the whole troupe in one value
;;   troupe-cli members.list       every member
;;   troupe-cli members.get id=... one member, or not-found
;;   troupe-cli chat member=assistant conversation=c1 text=...
;;                                 one turn, the reply when the engine ends it
;;
;; Permissions are declared per operation ('read / 'write / 'sensitive)
;; and enforced by the adapter's authorization policy, not here.

(require keel/operation
         keel/schema
         keel/value
         racket/format
         racket/string
         (only-in "chat.rkt" chat-turn!)
         (only-in "history.rkt" history-append! history-load)
         "members.rkt"
         "version.rkt")

(provide troupe-schema
         troupe-operations
         troupe-status
         current-members
         members-now
         members-store!)

;; The schema the operation types reference. Revision bumps whenever a
;; record, enum, parameter or result changes in a way adapters must notice.
(define troupe-schema
  (make-app-schema "io.turlamai.troupe.core" 4
                   #:records
                   (list (schema-record "Member"
                                        (list (schema-field "id" String)
                                              (schema-field "name" String)
                                              (schema-field "engine" String)
                                              (schema-field "model" String)
                                              (schema-field "state" (reference-type "MemberState"))
                                              (schema-field "capabilities" (list-type String))
                                              (schema-field "description" String)
                                              (schema-field "instructions" String)
                                              (schema-field "archived" Bool)))
                         (schema-record "Status"
                                        (list (schema-field "version" String)
                                              (schema-field "members" (list-type (reference-type "Member")))
                                              (schema-field "needs-owner" Int64)))
                         (schema-record "Reply"
                                        (list (schema-field "conversation" String)
                                              (schema-field "text" String)
                                              (schema-field "stopReason" String)))
                         (schema-record "Sent"
                                        (list (schema-field "conversation" String)
                                              (schema-field "state" String)))
                         (schema-record "Message"
                                        (list (schema-field "role" String)
                                              (schema-field "text" String)))
                         (schema-record "Conversation"
                                        (list (schema-field "conversation" String)
                                              (schema-field "state" String)
                                              (schema-field "messages" (list-type (reference-type "Message"))))))
                   #:enums
                   (list (schema-enum "MemberState" '(idle working needs offline))
                         (schema-enum "ConversationState" '(running ended)))))

;; The member store. The roster lives in a box so a save from a request
;; thread is seen by every thread; current-members is only an override
;; for tests. The first roster is the stored one, or the fresh-install
;; one when nothing was stored yet.
(define stored-roster (box (or (load-members) (default-members))))
(define current-members (make-parameter #f))
(define (members-now) (or (current-members) (unbox stored-roster)))

;; The roster store. Every change replaces one member in the box and
;; writes the whole file, so two surfaces editing different members
;; never overwrite each other's member.
(define (members-store! m)
  (define others (for/list ([o (in-list (members-now))] #:unless (string=? (member-id o) (member-id m))) o))
  (define members (append others (list m)))
  (set-box! stored-roster members)
  (save-members! members)
  m)

(define (members-create! m) (members-store! m))

;; The ids the owner addresses: members that are not archived.
(define (find-member id)
  (for/first ([m (in-list (members-now))]
              #:unless (member-archived m)
              #:when (string=? (member-id m) id))
    m))

;; Archive and restore address the archived ones too.
(define (find-any-member id)
  (for/first ([m (in-list (members-now))] #:when (string=? (member-id m) id)) m))

;; Capability names from the wire; an unknown name is dropped, not an
;; error, so a capability removed in a later version does not break a
;; stored roster.
(define (capabilities-from names)
  (if (list? names) (filter capability? (map string->symbol (filter string? names))) '()))

;; Turns started with chat.send, by conversation: the thread running
;; them. The turn runs on its own so the caller (an engine with a tool
;; timeout) gets an answer at once and reads the conversation later.
(define started-turns (make-hash))

(define (start-turn! m conversation text)
  (define th
    (thread (lambda ()
              (with-handlers ([exn:fail? (lambda (err)
                                           (history-append! conversation
                                                             (hash 'type "error" 'text (exn-message err))))])
                (chat-turn! (member-engine m) conversation text void #f #f (member-instructions m))))))
  (hash-set! started-turns conversation th)
  (hash "conversation" conversation "state" (conversation-state conversation)))

(define (conversation-state conversation)
  (define th (hash-ref started-turns conversation #f))
  (if (and th (thread-running? th)) "running" "ended"))

;; The member struct shadows racket's `member`, so the test is spelled out.
(define (spoken? e)
  (ormap (lambda (t) (equal? (hash-ref e 'type #f) t)) '("user" "agent" "error")))

(define (conversation-record conversation)
  (define messages
    (for/list ([e (in-list (history-load conversation))]
               #:when (spoken? e))
      (hash "role" (hash-ref e 'type "")
            "text" (hash-ref e 'text ""))))
  (hash "conversation" conversation
        "state" (conversation-state conversation)
        "messages" messages))

(define (member-record m)
  (hash "id" (member-id m)
        "name" (member-name m)
        "engine" (member-engine m)
        "model" (member-model m)
        "state" (symbol->string (member-state m))
        "capabilities" (map symbol->string (member-capabilities m))
        "description" (member-description m)
        "instructions" (member-instructions m)
        "archived" (member-archived m)))

;; The members every read surface shows: those not archived.
(define (members-shown) (active-members (members-now)))

(define (troupe-status)
  (define members (members-shown))
  (hash "version" app-version
        "members" (map member-record members)
        "needs-owner" (length (members-needing-owner members))))

(define not-found "not-found")
(define invalid-argument "invalid-argument")

(define troupe-operations
  (make-operation-table
   (list
    (make-operation "status" '() (reference-type "Status")
                    '()
                    #:description "The version, every member and how many wait for the owner."
                    #:permission 'read
                    #:handler (lambda (_input) (troupe-status)))
    (make-operation "members.list" '() (list-type (reference-type "Member"))
                    '()
                    #:description "Every member with its engine, state and capabilities; archived members are not listed."
                    #:permission 'read
                    #:handler (lambda (_input) (map member-record (members-shown))))
    (make-operation "members.get"
                    (list (schema-parameter "id" String))
                    (reference-type "Member")
                    (list not-found)
                    #:description "One member by id."
                    #:permission 'read
                    #:handler
                    (lambda (input)
                      (define m (find-member (hash-ref input "id")))
                      (if m
                          (member-record m)
                          (make-app-error not-found
                                          (format "no member named ~a" (hash-ref input "id"))
                                          (hash "id" (hash-ref input "id"))))))
    (make-operation "members.create"
                    (list (schema-parameter "name" String)
                          (schema-parameter "engine" String)
                          (schema-parameter "model" (optional-type String))
                          (schema-parameter "description" (optional-type String))
                          (schema-parameter "instructions" (optional-type String))
                          (schema-parameter "capabilities" (optional-type (list-type String))))
                    (reference-type "Member")
                    (list invalid-argument)
                    #:description "Add a member to the troupe and store it. The id is made from the name."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define name (string-trim (hash-ref input "name")))
                      (if (string=? name "")
                          (make-app-error invalid-argument "a member needs a name" (hash "name" ""))
                          (let ([taken (map member-id (members-now))])
                            (member-record
                             (members-create!
                              (member (fresh-member-id name taken)
                                      name
                                      (hash-ref input "engine")
                                      (or (hash-ref input "model" #f) "default")
                                      'idle
                                      (let ([given (hash-ref input "capabilities" #f)])
                                        (if given (capabilities-from given) '(ask-user artifacts)))
                                      (or (hash-ref input "description" #f) "")
                                      (or (hash-ref input "instructions" #f) "")
                                      #f)))))))
    (make-operation "members.update"
                    (list (schema-parameter "id" String)
                          (schema-parameter "name" (optional-type String))
                          (schema-parameter "engine" (optional-type String))
                          (schema-parameter "model" (optional-type String))
                          (schema-parameter "description" (optional-type String))
                          (schema-parameter "instructions" (optional-type String))
                          (schema-parameter "capabilities" (optional-type (list-type String)))
                          (schema-parameter "archived" (optional-type Bool)))
                    (reference-type "Member")
                    (list not-found invalid-argument)
                    #:description "Change the stored settings of a member; a field left out keeps its value."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define m (find-any-member (hash-ref input "id")))
                      (define given-name (hash-ref input "name" #f))
                      (cond [(not m)
                             (make-app-error not-found (format "no member named ~a" (hash-ref input "id"))
                                             (hash "id" (hash-ref input "id")))]
                            [(and given-name (string=? (string-trim given-name) ""))
                             (make-app-error invalid-argument "a member needs a name" (hash "id" (hash-ref input "id")))]
                            [else
                             (member-record
                              (members-store!
                               (member-change m
                                              #:name (or given-name (member-name m))
                                              #:engine (hash-ref input "engine" (member-engine m))
                                           #:model (hash-ref input "model" (member-model m))
                                           #:capabilities (let ([given (hash-ref input "capabilities" #f)])
                                                            (if given (capabilities-from given) (member-capabilities m)))
                                           #:description (hash-ref input "description" (member-description m))
                                           #:instructions (hash-ref input "instructions" (member-instructions m))
                                           #:archived (hash-ref input "archived" (member-archived m)))))])))
    (make-operation "members.archive"
                    (list (schema-parameter "id" String))
                    (reference-type "Member")
                    (list not-found)
                    #:description "Archive a member. It leaves every list but keeps its conversations; members.update with archived=false brings it back."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define m (find-any-member (hash-ref input "id")))
                      (if (not m)
                          (make-app-error not-found (format "no member named ~a" (hash-ref input "id"))
                                          (hash "id" (hash-ref input "id")))
                          (member-record (members-store! (member-change m #:archived #t))))))
    ;; One turn from the command line: the member's engine answers in the
    ;; given conversation. Blocks until the turn ends.
    (make-operation "chat"
                    (list (schema-parameter "member" String)
                          (schema-parameter "conversation" String)
                          (schema-parameter "text" String))
                    (reference-type "Reply")
                    (list not-found)
                    #:description "Hand a message to another member (its id) in a conversation and wait for its reply. Use this to delegate work to the member whose role fits; the reply is the text field."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define m (find-member (hash-ref input "member")))
                      (if (not m)
                          (make-app-error not-found
                                          (format "no member named ~a" (hash-ref input "member"))
                                          (hash "id" (hash-ref input "member")))
                          (let* ([reply ""]
                                 [result (chat-turn! (member-engine m) (hash-ref input "conversation") (hash-ref input "text")
                                                     (lambda (piece) (set! reply (string-append reply piece)))
                                                     #f #f (member-instructions m))])
                            (hash "conversation" (hash-ref input "conversation")
                                  "text" reply
                                  "stopReason" (hash-ref result 'stopReason ""))))))
    ;; The two-step form for engines with a tool timeout: send returns at
    ;; once, read shows the reply once the turn ended.
    (make-operation "chat.send"
                    (list (schema-parameter "member" String)
                          (schema-parameter "conversation" String)
                          (schema-parameter "text" String))
                    (reference-type "Sent")
                    (list not-found)
                    #:description "Start one turn for a member in a conversation and return at once; read the conversation later for the reply."
                    #:permission 'write
                    #:handler
                    (lambda (input)
                      (define m (find-member (hash-ref input "member")))
                      (if (not m)
                          (make-app-error not-found
                                          (format "no member named ~a" (hash-ref input "member"))
                                          (hash "id" (hash-ref input "member")))
                          (start-turn! m (hash-ref input "conversation") (hash-ref input "text")))))
    (make-operation "conversation.read"
                    (list (schema-parameter "conversation" String))
                    (reference-type "Conversation")
                    '()
                    #:description "The messages of a conversation and whether a turn is still running."
                    #:permission 'read
                    #:handler (lambda (input) (conversation-record (hash-ref input "conversation"))))
                    ) troupe-schema))

