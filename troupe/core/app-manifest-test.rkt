#lang racket/base

;; The manifest: every valid part kept, every bad entry dropped, a
;; missing or broken file the empty one.

(require rackunit
         json
         racket/file
         "app-manifest.rkt")

(define (tool-json [name "search"] [endpoint "api/tools/search"])
  (hasheq "name" name "description" "Find a note" "input_schema" (hasheq "type" "object" "properties" (hasheq "q" (hasheq "type" "string")) "required" (list "q"))
          "endpoint" endpoint))

(test-case "a full manifest keeps links, navigate and tools"
  (define m (parse-manifest
            (hasheq "links" (list (hasheq "target" "#/note/x" "describe" "A note") (hasheq "target" "https://evil"))
                    "navigate" "hash"
                    "tools" (list (tool-json) (hasheq "name" "Bad" "description" "x" "endpoint" "api/x")))))
  (check-equal? (length (app-manifest-links m)) 1)
  (check-equal? (app-link-target (car (app-manifest-links m))) "#/note/x")
  (check-equal? (app-link-describe (car (app-manifest-links m))) "A note")
  (check-equal? (app-manifest-navigate m) "hash")
  (check-equal? (length (app-manifest-tools m)) 1)
  (define t (car (app-manifest-tools m)))
  (check-equal? (app-tool-name t) "search")
  (check-equal? (app-tool-endpoint t) "api/tools/search")
  (check-equal? (hash-ref (app-tool-input-schema t) 'type) "object"))

(test-case "targets are app-relative pages only"
  (check-true (target-valid? "notes/x.html#top"))
  (check-true (target-valid? "?q=x"))
  (check-false (target-valid? "/abs.html"))
  (check-false (target-valid? "javascript:alert(1)"))
  (check-false (target-valid? "../secret.html"))
  (check-false (target-valid? "%2e%2e/secret.html"))
  (check-false (target-valid? "api/tools"))
  (check-false (target-valid? "")))

(test-case "endpoints stay under api/"
  (check-true (endpoint-valid? "api/tools/search"))
  (check-false (endpoint-valid? "tools/search"))
  (check-false (endpoint-valid? "api/../x"))
  (check-false (endpoint-valid? "api/search?x=1"))
  (check-false (endpoint-valid? "http://x/api/y"))
  (check-false (endpoint-valid? "api/")))

(test-case "a broken entry is dropped, the rest kept"
  (define m (parse-manifest
            (hasheq "tools" (list (tool-json "Bad")
                                  (tool-json "dup")
                                  (tool-json "dup")
                                  (tool-json "ok" "elsewhere/x")))))
  (check-equal? (map app-tool-name (app-manifest-tools m)) (list "dup")))

(test-case "no more than eight tools"
  (define many (for/list ([i (in-range 12)]) (tool-json (format "t~a" i))))
  (check-equal? (length (app-manifest-tools (parse-manifest (hasheq "tools" many)))) max-tools))

(test-case "a view names an html page of the app"
  (define (manifest-with-view page)
    (parse-manifest (hasheq "tools" (list (hasheq "name" "pick" "description" "d" "endpoint" "api/pick" "view" (hasheq "page" page))))))
  (define t (car (app-manifest-tools (manifest-with-view "plugins/pick.html"))))
  (check-equal? (app-tool-view t) "plugins/pick.html")
  (check-true (null? (app-manifest-tools (manifest-with-view "pick.txt")))))

(test-case "arguments are checked against the schema"
  (define schema (hash 'type "object" 'properties (hash 'q (hash 'type "string") 'n (hash 'type "integer" 'enum (list 1 2 3)))
                       'required (list "q")))
  (check-false (validate-arguments schema (hash 'q "x" 'n 2)))
  (check-false (validate-arguments schema (hash 'q "x")))
  (check-pred string? (validate-arguments schema (hash 'n 2)))
  (check-pred string? (validate-arguments schema (hash 'q 1 'n 2)))
  (check-pred string? (validate-arguments schema (hash 'q "x" 'n 4)))
  (check-pred string? (validate-arguments schema "not an object")))

(test-case "the file is read live and a broken one is the empty manifest"
  (define dir (make-temporary-file "troupe-manifest-~a" 'directory))
  (check-equal? (length (app-manifest-tools (read-manifest dir))) 0)
  (with-output-to-file (build-path dir manifest-name) (lambda () (display "{\"tools\": [{\"name\": \"a\", \"description\": \"d\", \"endpoint\": \"api/a\"}]}")))
  (check-equal? (map app-tool-name (app-manifest-tools (read-manifest dir))) (list "a"))
  (with-output-to-file (build-path dir manifest-name) (lambda () (display "{not json")) #:exists 'truncate)
  (check-equal? (length (app-manifest-tools (read-manifest dir))) 0))
