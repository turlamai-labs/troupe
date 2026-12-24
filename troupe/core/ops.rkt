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
         "members.rkt"
         "version.rkt")

(provide troupe-schema
         troupe-operations
         troupe-status
         current-members
         members-now
         members-save!)

;; The schema the operation types reference. Revision bumps whenever a
;; record, enum, parameter or result changes in a way adapters must notice.
(define troupe-schema
  (make-app-schema "io.turlamai.troupe.core" 2
                   #:records
                   (list (schema-record "Member"
                                        (list (schema-field "id" String)
                                              (schema-field "name" String)
                                              (schema-field "engine" String)
                                              (schema-field "model" String)
                                              (schema-field "state" (reference-type "MemberState"))
                                              (schema-field "capabilities" (list-type String))
                                              (schema-field "role" String)
                                              (schema-field "instructions" String)))
                         (schema-record "Status"
                                        (list (schema-field "version" String)
                                              (schema-field "members" (list-type (reference-type "Member")))
                                              (schema-field "needs-owner" Int64)))
                         (schema-record "Reply"
                                        (list (schema-field "conversation" String)
                                              (schema-field "text" String)
                                              (schema-field "stopReason" String))))
                   #:enums
                   (list (schema-enum "MemberState" '(idle working needs offline)))))

;; The member store. The roster lives in a box so a save from a request
;; thread is seen by every thread; current-members is only an override
;; for tests. The first roster is the stored one, or the fresh-install
;; one when nothing was stored yet.
(define stored-roster (box (or (load-members) (default-members))))
(define current-members (make-parameter #f))
(define (members-now) (or (current-members) (unbox stored-roster)))

;; Replaces the roster with records from the interface and stores it.
;; Ids and engines are kept as given; an unknown engine only shows as
;; not installed on the engine page.
(define (members-save! records)
  (define current (members-now))
  (define members
    (for/list ([r (in-list records)])
      (record->member r (for/first ([m (in-list current)] #:when (equal? (hash-ref r 'id #f) (member-id m))) m))))
  (set-box! stored-roster members)
  (save-members! members)
  members)

(define (find-member id)
  (for/first ([m (in-list (members-now))] #:when (string=? (member-id m) id)) m))

(define (member-record m)
  (hash "id" (member-id m)
        "name" (member-name m)
        "engine" (member-engine m)
        "model" (member-model m)
        "state" (symbol->string (member-state m))
        "capabilities" (map symbol->string (member-capabilities m))
        "role" (member-role m)
        "instructions" (member-instructions m)))

(define (troupe-status)
  (define members (members-now))
  (hash "version" app-version
        "members" (map member-record members)
        "needs-owner" (length (members-needing-owner members))))

(define not-found "not-found")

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
                    #:description "Every member with its engine, state and capabilities."
                    #:permission 'read
                    #:handler (lambda (_input) (map member-record (members-now))))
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
    (make-operation "members.save"
                    (list (schema-parameter "members" (list-type (reference-type "Member"))))
                    (list-type (reference-type "Member"))
                    '()
                    #:description "Replace the roster with the given members and store it."
                    #:permission 'write
                    #:handler (lambda (input)
                                (map member-record (members-save! (hash-ref input "members")))))
    ;; One turn from the command line: the member's engine answers in the
    ;; given conversation. Blocks until the turn ends.
    (make-operation "chat"
                    (list (schema-parameter "member" String)
                          (schema-parameter "conversation" String)
                          (schema-parameter "text" String))
                    (reference-type "Reply")
                    (list not-found)
                    #:description "Send one message as a member and wait for the engine's reply."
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
                    ) troupe-schema))

