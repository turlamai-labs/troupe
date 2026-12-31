#lang racket/base

;; The workspace skills library: one directory per skill beside the agents
;; directory, each holding a SKILL.md in the agentskills.io shape. The
;; library is shared by every agent in the workspace; an agent's enabled
;; skills are a list of names stored on the agent record. The per-agent
;; agents/<id>/skills/ directory (memory.rkt) stays for skills the agent
;; writes for itself.
;;
;;   workspaces/<ws>/skills/<name>/SKILL.md
;;
;; A SKILL.md begins with a front matter block naming `description`; the
;; skill's name is its directory. The markdown body is what an engine is
;; told to read before a task the skill covers.

(provide current-skills-dir
         workspace-skills-dir
         valid-skill-name?
         list-workspace-skills
         read-workspace-skill
         create-workspace-skill!
         delete-workspace-skill!
         exn:fail:skill
         exn:fail:skill?
         exn:fail:skill-code)

(require racket/file
         racket/match
         racket/path
         racket/string)

(define skill-file "SKILL.md")

;; Where the library lives; a parameter so tests point it at a temp dir,
;; the same way current-agents-dir is bound per account and workspace.
(define current-skills-dir
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "skills")))

(define (workspace-skills-dir) (current-skills-dir))

;; Skill ids are lowercase letters, digits and dashes, starting with a
;; letter or digit, up to 64 characters.
(define (valid-skill-name? name)
  (and (string? name)
       (<= 1 (string-length name) 64)
       (regexp-match? #rx"^[a-z0-9][a-z0-9-]*$" name)))

;; Raised for a library refusal: `code` is one of `bad-skill-name`,
;; `skill-exists`, `no-such-skill`, the same error-condition style the
;; operation table maps to a 400 or 404.
(struct exn:fail:skill exn:fail (code) #:transparent)

(define (skill-error code message)
  (raise (exn:fail:skill message (current-continuation-marks) code)))

;; A plain id is followed into the library; anything with a separator
;; could reach outside the skills directory.
(define (skill-dir name)
  (unless (valid-skill-name? name)
    (skill-error 'bad-skill-name (format "invalid skill name ~a" name)))
  (build-path (workspace-skills-dir) name))

;; The `description:` line from the front matter block, or #f when the
;; file has no front matter or no description.
(define (front-matter-description text)
  (define lines (string-split text "\n"))
  (if (not (and (pair? lines) (string=? (string-trim (car lines)) "---")))
      #f
      (let loop ([rest (cdr lines)])
        (match rest
          ['() #f]
          [(cons line _) #:when (string=? (string-trim line) "---") #f]
          [(cons line more)
           (define m (regexp-match #rx"^description:[ \t]*(.*)$" (string-trim line)))
           (if m
               (string-trim (cadr m) #px"[\"']")
               (loop more))]))))

(define (skill-record name markdown)
  (hasheq 'name name
          'description (or (front-matter-description markdown) "")
          'markdown markdown))

;; Every skill in the library: one record per directory that holds a
;; SKILL.md, with its name, description and markdown body.
(define (list-workspace-skills)
  (define dir (workspace-skills-dir))
  (if (not (directory-exists? dir))
      '()
      (filter values
              (for/list ([entry (in-list (directory-list dir))])
                (define name (path->string entry))
                (define file (build-path dir entry skill-file))
                (and (directory-exists? (build-path dir entry))
                     (file-exists? file)
                     (skill-record name (file->string file)))))))

;; The markdown body of one skill, or #f when the name is unknown.
(define (read-workspace-skill name)
  (with-handlers ([exn:fail? (lambda (_) #f)])
    (define dir (skill-dir name))
    (define file (build-path dir skill-file))
    (and (file-exists? file) (file->string file))))

;; Writes a new skill: the name must be valid and unused, the markdown
;; stored under its directory. Returns the skill record.
(define (create-workspace-skill! name markdown)
  (unless (valid-skill-name? name)
    (skill-error 'bad-skill-name (format "invalid skill name ~a" name)))
  (define dir (skill-dir name))
  (when (directory-exists? dir)
    (skill-error 'skill-exists (format "skill ~a already exists" name)))
  (make-directory* dir)
  (display-to-file markdown (build-path dir skill-file) #:exists 'replace)
  (skill-record name markdown))

;; Removes a skill from the library. An unknown name is a no-such-skill
;; error.
(define (delete-workspace-skill! name)
  (unless (valid-skill-name? name)
    (skill-error 'bad-skill-name (format "invalid skill name ~a" name)))
  (define dir (skill-dir name))
  (if (not (directory-exists? dir))
      (skill-error 'no-such-skill (format "no such skill ~a" name))
      (delete-directory/files dir)))
