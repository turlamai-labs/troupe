#lang racket/base

;; The operation table: every use case Troupe exposes, once. The CLI and
;; the MCP server are thin adapters over this table (keel/cli,
;; mcp-stdio); the interfaces call the same handlers. Nothing in the
;; table knows which adapter called it.
;;
;;   troupe-cli --help             lists the operations
;;   troupe-cli status             the whole troupe in one value
;;   troupe-cli agents.list        every agent
;;   troupe-cli agents.get id=...  one agent, or not-found
;;
;; Permissions are declared per operation ('read / 'write / 'sensitive)
;; and enforced by the adapter's authorization policy, not here.

(require keel/operation
         keel/schema
         keel/value
         racket/format
         "agents.rkt"
         "version.rkt")

(provide troupe-schema
         troupe-operations
         troupe-status
         current-agents)

;; The schema the operation types reference. Revision bumps whenever a
;; record, enum, parameter or result changes in a way adapters must notice.
;; Revision 2: Member -> Agent, the per-record capability list is gone.
(define troupe-schema
  (make-app-schema "io.turlamai.troupe.core" 2
                   #:records
                   (list (schema-record "Agent"
                                        (list (schema-field "id" String)
                                              (schema-field "name" String)
                                              (schema-field "engine" String)
                                              (schema-field "model" String)
                                              (schema-field "state" (reference-type "AgentState"))))
                         (schema-record "Status"
                                        (list (schema-field "version" String)
                                              (schema-field "agents" (list-type (reference-type "Agent")))
                                              (schema-field "needs-owner" Int64))))
                   #:enums
                   (list (schema-enum "AgentState" '(idle working needs offline)))))

;; The agent store. A parameter so tests and the server can supply their
;; own; the default is the fresh-install roster until persistence lands.
(define current-agents (make-parameter (default-agents)))

(define (find-agent id)
  (for/first ([a (in-list (current-agents))] #:when (string=? (agent-id a) id)) a))

(define (agent-record a)
  (hash "id" (agent-id a)
        "name" (agent-name a)
        "engine" (agent-engine a)
        "model" (agent-model a)
        "state" (symbol->string (agent-state a))))

(define (troupe-status)
  (define agents (current-agents))
  (hash "version" app-version
        "agents" (map agent-record agents)
        "needs-owner" (length (agents-needing-owner agents))))

(define not-found "not-found")

(define troupe-operations
  (make-operation-table
   (list
    (make-operation "status" '() (reference-type "Status")
                    '()
                    #:description "The version, every agent and how many wait for the owner."
                    #:permission 'read
                    #:handler (lambda (_input) (troupe-status)))
    (make-operation "agents.list" '() (list-type (reference-type "Agent"))
                    '()
                    #:description "Every agent with its engine and state."
                    #:permission 'read
                    #:handler (lambda (_input) (map agent-record (current-agents))))
    (make-operation "agents.get"
                    (list (schema-parameter "id" String))
                    (reference-type "Agent")
                    (list not-found)
                    #:description "One agent by id."
                    #:permission 'read
                    #:handler
                    (lambda (input)
                      (define a (find-agent (hash-ref input "id")))
                      (if a
                          (agent-record a)
                          (make-app-error not-found
                                          (format "no agent named ~a" (hash-ref input "id"))
                                          (hash "id" (hash-ref input "id")))))))
   troupe-schema))
