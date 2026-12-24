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
;;
;; Permissions are declared per operation ('read / 'write / 'sensitive)
;; and enforced by the adapter's authorization policy, not here.

(require keel/operation
         keel/schema
         keel/value
         racket/format
         "members.rkt"
         "version.rkt")

(provide troupe-schema
         troupe-operations
         troupe-status
         current-members)

;; The schema the operation types reference. Revision bumps whenever a
;; record, enum, parameter or result changes in a way adapters must notice.
(define troupe-schema
  (make-app-schema "io.turlamai.troupe.core" 1
                   #:records
                   (list (schema-record "Member"
                                        (list (schema-field "id" String)
                                              (schema-field "name" String)
                                              (schema-field "engine" String)
                                              (schema-field "model" String)
                                              (schema-field "state" (reference-type "MemberState"))
                                              (schema-field "capabilities" (list-type String))))
                         (schema-record "Status"
                                        (list (schema-field "version" String)
                                              (schema-field "members" (list-type (reference-type "Member")))
                                              (schema-field "needs-owner" Int64))))
                   #:enums
                   (list (schema-enum "MemberState" '(idle working needs offline)))))

;; The member store. A parameter so tests and the server can supply their
;; own; the default is the fresh-install roster until persistence lands.
(define current-members (make-parameter (default-members)))

(define (find-member id)
  (for/first ([m (in-list (current-members))] #:when (string=? (member-id m) id)) m))

(define (member-record m)
  (hash "id" (member-id m)
        "name" (member-name m)
        "engine" (member-engine m)
        "model" (member-model m)
        "state" (symbol->string (member-state m))
        "capabilities" (map symbol->string (member-capabilities m))))

(define (troupe-status)
  (define members (current-members))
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
                    #:handler (lambda (_input) (map member-record (current-members))))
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
                                          (hash "id" (hash-ref input "id")))))))
   troupe-schema))
