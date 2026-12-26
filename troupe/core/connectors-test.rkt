#lang racket/base

;; Connector store: the wire list round-trips through disk and becomes the
;; session/new shape; records without a command or url are dropped.

(require racket/file
         rackunit
         "connectors.rkt")

(define file (make-temporary-file "troupe-connectors~a.json"))
(parameterize ([current-connectors-file file])
  (check-equal? (load-connectors) '())

  (define saved
    (save-connectors! (list (hash "name" "gh" "command" "npx" "args" (list "-y" "@modelcontextprotocol/server-github") "url" "")
                          (hash "name" "remote" "url" "https://example.test/mcp"))))
  (check-equal? (length saved) 2)

  (define loaded (load-connectors))
  (check-equal? (map connector-name loaded) '("gh" "remote"))
  (check-equal? (connector-args (car loaded)) '("-y" "@modelcontextprotocol/server-github"))

  (define mcp (connectors->mcp loaded))
  (check-equal? (hash-ref (car mcp) 'name) "gh")
  (check-equal? (hash-ref (car mcp) 'command) "npx")
  (check-equal? (hash-ref (car mcp) 'args) '("-y" "@modelcontextprotocol/server-github"))
  (check-equal? (hash-ref (cadr mcp) 'type) "http")
  (check-equal? (hash-ref (cadr mcp) 'url) "https://example.test/mcp")

  ;; An entry with nothing to start is not kept.
  (save-connectors! (list (hash "name" "empty")))
  (check-equal? (load-connectors) '()))

(delete-file file)
