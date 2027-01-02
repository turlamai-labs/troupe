#lang racket/base

;; What an agent keeps between conversations: a memory directory and a
;; skills directory of its own, markdown the agent writes with its
;; file tools. One directory per agent beside the roster, in the
;; engine-agnostic shape Claude Code's native memory uses, so the same
;; files serve whichever engine runs the agent:
;;
;;   <agents>/<id>/memory/MEMORY.md      the index: one line per topic
;;   <agents>/<id>/memory/<topic>.md     what was learned, one file a topic
;;   <agents>/<id>/skills/<name>/SKILL.md  a skill: when to use it, how
;;
;; How an engine is pointed at it is the engine's business:
;;   claude-code   CLAUDE_COWORK_MEMORY_PATH_OVERRIDE moves Claude
;;                 Code's own memory there (MEMORY.md is read at the
;;                 start of every session and written with its memory
;;                 tool, no notice needed); skills are named in the text.
;;   others        a notice in front of the first prompt names both
;;                 directories and the protocol.
;;
;; Nothing here touches the engine's own configuration or sign-in
;; directories: Claude Code's and Codex's session transcripts stay where
;; they are, so resuming a conversation is unaffected.

(require racket/file
         racket/format
         racket/string)

(provide current-agents-dir
         agent-memory-dir
         agent-skills-dir
         agent-dirs-ensure!
         agent-dirs-delete!
         agent-environment
         agent-notice
         agent-notice/skills)

(define current-agents-dir
  (make-parameter (build-path (find-system-path 'pref-dir) "Troupe" "agents")))

(define (agent-memory-dir id) (build-path (current-agents-dir) id "memory"))
(define (agent-skills-dir id) (build-path (current-agents-dir) id "skills"))

;; The directories exist before an engine is told about them, so the
;; first read is an empty index rather than a missing path.
(define (agent-dirs-ensure! id)
  (make-directory* (agent-memory-dir id))
  (make-directory* (agent-skills-dir id))
  (define index (build-path (agent-memory-dir id) "MEMORY.md"))
  (unless (file-exists? index)
    (display-to-file "# Memory\n\nOne line per topic: - [Title](file.md) — what it holds.\n" index))
  (void))

;; Removes an agent's directories with the agent. Only a plain id is
;; followed: an id with a path separator could reach outside the
;; agents directory.
(define (agent-dirs-delete! id)
  (when (regexp-match? #rx"^[a-z0-9-]+$" id)
    (define dir (build-path (current-agents-dir) id))
    (when (directory-exists? dir) (delete-directory/files dir)))
  (void))

;; Variables the engine reads at start for this agent's memory.
(define (agent-environment engine-id id)
  (cond [(equal? engine-id "claude-code")
         (agent-dirs-ensure! id)
         (list (cons "CLAUDE_COWORK_MEMORY_PATH_OVERRIDE" (path->string (agent-memory-dir id))))]
        [else '()]))

;; The text an engine without native memory of its own is told, in
;; front of the agent's standing text. Claude Code gets only the skills
;; half: its memory is loaded by itself. skills-clause replaces the
;; skills sentence: a node turn points the engine at the task skills it
;; materialized in the conversation directory (or says they are inlined);
;; #f keeps the agent's own skills directory, true for the local path.
(define (agent-notice/skills engine-id id [skills-clause #f])
  (agent-dirs-ensure! id)
  (define memory (path->string (agent-memory-dir id)))
  (define skills (path->string (agent-skills-dir id)))
  (string-append
   (if (equal? engine-id "claude-code")
       ""
       (format "Your memory directory is ~a. MEMORY.md there is the index, one line per topic file. Read the index at the start of a conversation and any topic file that bears on the work. When you learn something durable about the owner, their preferences, their projects or how a task should be done, write it there: one markdown file per topic, and a one-line pointer in MEMORY.md.\n\n" memory))
   (or skills-clause
       (format "Your skills are in ~a: each is a folder with a SKILL.md that says when to use it and how. Before a task a skill covers, read that SKILL.md and follow it. When the owner asks for a new skill, write it there in the same shape." skills))))

(define (agent-notice engine-id id)
  (agent-notice/skills engine-id id #f))
