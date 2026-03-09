;; ResearchDAO Smart Contract
;; A decentralized autonomous organization for research collaboration
;; Enables proposal submission, voting, contribution tracking, and token rewards

;; Constants
(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-UNAUTHORIZED (err u401))
(define-constant ERR-NOT-FOUND (err u404))
(define-constant ERR-INVALID-AMOUNT (err u400))
(define-constant ERR-INSUFFICIENT-BALANCE (err u402))
(define-constant ERR-ALREADY-VOTED (err u403))
(define-constant ERR-VOTING-ENDED (err u405))
(define-constant ERR-PROPOSAL-NOT-ACTIVE (err u406))
(define-constant ERR-INVALID-PROPOSAL (err u407))
(define-constant ERR-INSUFFICIENT-STAKE (err u408))

;; Token configuration
(define-constant TOKEN-NAME "ResearchDAO Token")
(define-constant TOKEN-SYMBOL "RDAO")
(define-constant TOKEN-DECIMALS u6)
(define-constant TOTAL-SUPPLY u100000000000000) ;; 100M tokens with 6 decimals
(define-constant PROPOSAL-BOND u1000000) ;; 1M microTokens required to submit proposal
(define-constant VOTING-PERIOD u144) ;; ~24 hours in blocks (assuming 10min blocks)
(define-constant QUORUM-THRESHOLD u30) ;; 30% of total tokens required for quorum

;; Data Variables
(define-data-var token-total-supply uint TOTAL-SUPPLY)
(define-data-var proposal-counter uint u0)
(define-data-var member-counter uint u0)

;; Data Maps
(define-map token-balances principal uint)
(define-map member-info principal {
    joined-at: uint,
    total-contributions: uint,
    reputation-score: uint,
    tokens-earned: uint
})

(define-map proposals uint {
    id: uint,
    title: (string-ascii 100),
    description: (string-ascii 500),
    proposer: principal,
    funding-amount: uint,
    status: (string-ascii 20), ;; "active", "approved", "rejected", "completed"
    created-at: uint,
    voting-ends-at: uint,
    yes-votes: uint,
    no-votes: uint,
    total-voters: uint,
    executed: bool
})

(define-map proposal-votes {proposal-id: uint, voter: principal} {
    vote: bool,
    tokens-used: uint,
    voted-at: uint
})

(define-map research-contributions uint {
    proposal-id: uint,
    contributor: principal,
    description: (string-ascii 300),
    value-score: uint,
    submitted-at: uint,
    verified: bool,
    reward-claimed: bool
})

(define-map contribution-counter uint uint)

;; Initialize contract with initial token distribution
(define-private (initialize)
    (begin
        ;; Mint initial supply to contract owner
        (map-set token-balances CONTRACT-OWNER TOTAL-SUPPLY)
        ;; Initialize contract owner as first member
        (map-set member-info CONTRACT-OWNER {
            joined-at: stacks-block-height,
            total-contributions: u0,
            reputation-score: u100,
            tokens-earned: u0
        })
        (var-set member-counter u1)
        (ok true)
    )
)

;; Token functions
(define-read-only (get-token-balance (account principal))
    (default-to u0 (map-get? token-balances account))
)

(define-read-only (get-total-supply)
    (var-get token-total-supply)
)

(define-private (transfer-tokens (from principal) (to principal) (amount uint))
    (let (
        (from-balance (get-token-balance from))
        (to-balance (get-token-balance to))
    )
        (if (>= from-balance amount)
            (begin
                (map-set token-balances from (- from-balance amount))
                (map-set token-balances to (+ to-balance amount))
                (ok amount)
            )
            ERR-INSUFFICIENT-BALANCE
        )
    )
)

(define-private (mint-tokens (recipient principal) (amount uint))
    (let (
        (current-balance (get-token-balance recipient))
    )
        (map-set token-balances recipient (+ current-balance amount))
        (ok amount)
    )
)

;; Member management functions
(define-public (join-dao)
    (let (
        (member-exists (is-some (map-get? member-info tx-sender)))
    )
        (if member-exists
            (ok false) ;; Already a member
            (begin
                (map-set member-info tx-sender {
                    joined-at: stacks-block-height,
                    total-contributions: u0,
                    reputation-score: u50, ;; Starting reputation
                    tokens-earned: u0
                })
                (var-set member-counter (+ (var-get member-counter) u1))
                ;; Give welcome tokens
                (unwrap-panic (mint-tokens tx-sender u10000000)) ;; 10 tokens
                (ok true)
            )
        )
    )
)

(define-read-only (get-member-info (member principal))
    (map-get? member-info member)
)

(define-read-only (get-member-count)
    (var-get member-counter)
)

;; Proposal functions
(define-public (submit-proposal (title (string-ascii 100)) (description (string-ascii 500)) (funding-amount uint))
    (let (
        (proposer-balance (get-token-balance tx-sender))
        (proposal-id (+ (var-get proposal-counter) u1))
        (voting-end (+ stacks-block-height VOTING-PERIOD))
    )
        ;; Check if proposer has enough tokens for bond
        (if (< proposer-balance PROPOSAL-BOND)
            ERR-INSUFFICIENT-STAKE
            (begin
                ;; Lock proposal bond
                (try! (transfer-tokens tx-sender (as-contract tx-sender) PROPOSAL-BOND))
                ;; Create proposal
                (map-set proposals proposal-id {
                    id: proposal-id,
                    title: title,
                    description: description,
                    proposer: tx-sender,
                    funding-amount: funding-amount,
                    status: "active",
                    created-at: stacks-block-height,
                    voting-ends-at: voting-end,
                    yes-votes: u0,
                    no-votes: u0,
                    total-voters: u0,
                    executed: false
                })
                (var-set proposal-counter proposal-id)
                (map-set contribution-counter proposal-id u0)
                (ok proposal-id)
            )
        )
    )
)

(define-public (vote-on-proposal (proposal-id uint) (vote bool))
    (let (
        (proposal (unwrap! (map-get? proposals proposal-id) ERR-NOT-FOUND))
        (voter-balance (get-token-balance tx-sender))
        (vote-key {proposal-id: proposal-id, voter: tx-sender})
        (existing-vote (map-get? proposal-votes vote-key))
    )
        ;; Check if already voted
        (if (is-some existing-vote)
            ERR-ALREADY-VOTED
            ;; Check if voting period is still active
            (if (> stacks-block-height (get voting-ends-at proposal))
                ERR-VOTING-ENDED
                ;; Check if proposal is active
                (if (not (is-eq (get status proposal) "active"))
                    ERR-PROPOSAL-NOT-ACTIVE
                    ;; Check if voter has tokens
                    (if (is-eq voter-balance u0)
                        ERR-INSUFFICIENT-BALANCE
                        (begin
                            ;; Record vote
                            (map-set proposal-votes vote-key {
                                vote: vote,
                                tokens-used: voter-balance,
                                voted-at: stacks-block-height
                            })
                            ;; Update proposal vote counts
                            (if vote
                                (map-set proposals proposal-id (merge proposal {
                                    yes-votes: (+ (get yes-votes proposal) voter-balance),
                                    total-voters: (+ (get total-voters proposal) u1)
                                }))
                                (map-set proposals proposal-id (merge proposal {
                                    no-votes: (+ (get no-votes proposal) voter-balance),
                                    total-voters: (+ (get total-voters proposal) u1)
                                }))
                            )
                            (ok true)
                        )
                    )
                )
            )
        )
    )
)

(define-public (finalize-proposal (proposal-id uint))
    (let (
        (proposal (unwrap! (map-get? proposals proposal-id) ERR-NOT-FOUND))
        (total-votes (+ (get yes-votes proposal) (get no-votes proposal)))
        (quorum-met (>= total-votes (/ (* TOTAL-SUPPLY QUORUM-THRESHOLD) u100)))
        (proposal-approved (> (get yes-votes proposal) (get no-votes proposal)))
    )
        ;; Check if voting period has ended
        (if (< stacks-block-height (get voting-ends-at proposal))
            ERR-VOTING-ENDED
            ;; Check if already executed
            (if (get executed proposal)
                ERR-INVALID-PROPOSAL
                (begin
                    ;; Determine outcome and update status
                    (if (and quorum-met proposal-approved)
                        (begin
                            (map-set proposals proposal-id (merge proposal {
                                status: "approved",
                                executed: true
                            }))
                            ;; Return bond to proposer
                            (try! (as-contract (transfer-tokens tx-sender (get proposer proposal) PROPOSAL-BOND)))
                            (ok "approved")
                        )
                        (begin
                            (map-set proposals proposal-id (merge proposal {
                                status: "rejected",
                                executed: true
                            }))
                            ;; Bond stays in contract for rejected proposals
                            (ok "rejected")
                        )
                    )
                )
            )
        )
    )
)

;; Research contribution functions
(define-public (contribute-to-research (proposal-id uint) (description (string-ascii 300)) (value-score uint))
    (let (
        (proposal (unwrap! (map-get? proposals proposal-id) ERR-NOT-FOUND))
        (contribution-id (+ (default-to u0 (map-get? contribution-counter proposal-id)) u1))
        (member-data (unwrap! (map-get? member-info tx-sender) ERR-UNAUTHORIZED))
    )
        ;; Check if proposal is approved
        (if (not (is-eq (get status proposal) "approved"))
            ERR-PROPOSAL-NOT-ACTIVE
            ;; Check value score is reasonable
            (if (> value-score u100)
                ERR-INVALID-AMOUNT
                (begin
                    ;; Record contribution
                    (map-set research-contributions contribution-id {
                        proposal-id: proposal-id,
                        contributor: tx-sender,
                        description: description,
                        value-score: value-score,
                        submitted-at: stacks-block-height,
                        verified: false,
                        reward-claimed: false
                    })
                    ;; Update contribution counter
                    (map-set contribution-counter proposal-id contribution-id)
                    ;; Update member info
                    (map-set member-info tx-sender (merge member-data {
                        total-contributions: (+ (get total-contributions member-data) u1),
                        reputation-score: (+ (get reputation-score member-data) (/ value-score u10))
                    }))
                    (ok contribution-id)
                )
            )
        )
    )
)

(define-public (verify-contribution (contribution-id uint))
    (let (
        (contribution (unwrap! (map-get? research-contributions contribution-id) ERR-NOT-FOUND))
        (proposal (unwrap! (map-get? proposals (get proposal-id contribution)) ERR-NOT-FOUND))
    )
        ;; Only proposal proposer can verify contributions
        (if (not (is-eq tx-sender (get proposer proposal)))
            ERR-UNAUTHORIZED
            (begin
                (map-set research-contributions contribution-id (merge contribution {
                    verified: true
                }))
                (ok true)
            )
        )
    )
)

(define-public (claim-rewards (contribution-id uint))
    (let (
        (contribution (unwrap! (map-get? research-contributions contribution-id) ERR-NOT-FOUND))
        (reward-amount (* (get value-score contribution) u100000)) ;; 0.1 tokens per value point
        (member-data (unwrap! (map-get? member-info tx-sender) ERR-UNAUTHORIZED))
    )
        ;; Check if contribution belongs to caller
        (if (not (is-eq tx-sender (get contributor contribution)))
            ERR-UNAUTHORIZED
            ;; Check if contribution is verified
            (if (not (get verified contribution))
                ERR-UNAUTHORIZED
                ;; Check if reward already claimed
                (if (get reward-claimed contribution)
                    ERR-INVALID-PROPOSAL
                    (begin
                        ;; Mint reward tokens
                        (unwrap-panic (mint-tokens tx-sender reward-amount))
                        ;; Mark as claimed
                        (map-set research-contributions contribution-id (merge contribution {
                            reward-claimed: true
                        }))
                        ;; Update member earned tokens
                        (map-set member-info tx-sender (merge member-data {
                            tokens-earned: (+ (get tokens-earned member-data) reward-amount)
                        }))
                        (ok reward-amount)
                    )
                )
            )
        )
    )
)

;; Read-only functions
(define-read-only (get-proposal (proposal-id uint))
    (map-get? proposals proposal-id)
)

(define-read-only (get-proposal-count)
    (var-get proposal-counter)
)

(define-read-only (get-contribution (contribution-id uint))
    (map-get? research-contributions contribution-id)
)

(define-read-only (get-contribution-count (proposal-id uint))
    (default-to u0 (map-get? contribution-counter proposal-id))
)

(define-read-only (calculate-rewards (contribution-id uint))
    (match (map-get? research-contributions contribution-id)
        contribution (* (get value-score contribution) u100000)
        u0
    )
)

(define-read-only (get-vote (proposal-id uint) (voter principal))
    (map-get? proposal-votes {proposal-id: proposal-id, voter: voter})
)

;; Initialize the contract
(initialize)

;; title: research-dao
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

