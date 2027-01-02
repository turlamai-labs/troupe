#lang racket/base

;; The entry must not print. `raco exe` prints every non-void result of the
;; entry module's top-level forms, and a packaged GUI executable that
;; prints makes the Racket runtime open a console window, which stays open
;; after exit ("[Exited. Close box or Ctrl-C closes the console.]"). So
;; every value-producing form in the entry and in the engine's module body
;; is wrapped in void; a bare call that returns a value fails here.
(module+ test
  (require rackunit
           racket/list
           racket/path
           racket/runtime-path)

  (define definition-heads
    '(define define-values define-syntax define-syntax-rule define/contract
       define-record-type define-runtime-path module module+ require
       provide struct struct/derived))

  ;; Top-level forms of a module source, read as data.
  (define (module-forms path)
    (parameterize ([read-accept-reader #t]
                   [read-accept-lang #t]
                   [current-load-relative-directory (path-only path)])
      (call-with-input-file path
        (lambda (in)
          (define form (read in))
          (unless (and (list? form) (eq? (car form) 'module))
            (error 'silent-entry-test "not a module source: ~a" path))
          ;; `(module id module-path body ...)`, the body wrapped in
          ;; #%module-begin by `#lang`.
          (define body (cdddr form))
          (if (and (pair? body) (pair? (car body)) (eq? (caar body) '#%module-begin))
              (cdr (car body))
              body)))))

  (define (definition-form? form)
    (and (list? form)
         (symbol? (car form))
         (or (memq (car form) definition-heads)
             ;; define-api-routes and friends bind names like `define` does
             (regexp-match? #rx"^define" (symbol->string (car form))))))

  ;; Every form that is not a definition must be `(void ...)`: its value
  ;; would otherwise reach the entry's printer. `let-values` only binds the
  ;; values run-app returns, so its body must be the void form; a
  ;; `parameterize` only sets parameters around its body, which is checked
  ;; the same way.
  (define (check-silent-forms! path forms)
    (for ([form (in-list forms)])
      (cond
        [(definition-form? form) (void)]
        [(and (list? form) (eq? (car form) 'let-values))
         (define body (last form))
         (with-check-info* (list (make-check-info 'file (object-name path))
                                 (make-check-info 'form form))
           (lambda ()
             (check-true (and (list? body) (eq? (car body) 'void))
                         "a let-values body must end in (void ...)")))]
        [(and (list? form) (eq? (car form) 'parameterize))
         (check-silent-forms! path (cddr form))]
        [else
        (with-check-info* (list (make-check-info 'file (object-name path))
                                (make-check-info 'form form))
          (lambda ()
            (check-true (and (list? form) (eq? (car form) 'void))
                        "a value-producing top-level form must be wrapped in (void ...)")))])))

  (define-runtime-path repo-root "..")
  (define entry (simplify-path (build-path repo-root "main.rkt")))
  (define engine (simplify-path (build-path repo-root "shared" "engine" "main.rkt")))

  (check-silent-forms! entry (module-forms entry))

  ;; The `main` submodule's body is printed the same way.
  (define main-submodule
    (for/first ([form (in-list (module-forms entry))]
                #:when (and (list? form) (eq? (car form) 'module+)
                            (eq? (cadr form) 'main)))
      form))
  (check-true (list? main-submodule) "main.rkt must declare a main submodule")
  (check-silent-forms! entry (cddr main-submodule))

  ;; The engine starts the app server from its module body; its result is
  ;; the loopback URL.
  (check-silent-forms! engine (module-forms engine)))
