;; AidVault - Community-Weighted Charitable Donation Governance
;; Channels charitable donation allocation through community-weighted
;; governance and transparent disbursement logic.

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-OWNER             (err u100))
(define-constant ERR-NOT-MEMBER            (err u101))
(define-constant ERR-ALREADY-MEMBER        (err u102))
(define-constant ERR-ZERO-AMOUNT           (err u103))
(define-constant ERR-PROPOSAL-NOT-FOUND    (err u104))
(define-constant ERR-PROPOSAL-ACTIVE       (err u105))
(define-constant ERR-PROPOSAL-CLOSED       (err u106))
(define-constant ERR-ALREADY-VOTED         (err u107))
(define-constant ERR-QUORUM-NOT-MET        (err u108))
(define-constant ERR-PROPOSAL-REJECTED     (err u109))
(define-constant ERR-PROPOSAL-EXECUTED     (err u110))
(define-constant ERR-INSUFFICIENT-FUNDS    (err u111))
(define-constant ERR-INVALID-RECIPIENT     (err u112))
(define-constant ERR-VOTING-WINDOW-OPEN    (err u113))
(define-constant ERR-INVALID-DURATION      (err u114))
(define-constant ERR-SELF-VOTE             (err u115))
(define-constant ERR-ALREADY-REGISTERED   (err u116))
(define-constant ERR-DONATION-PAUSED       (err u117))

;; Governance parameters
(define-constant MIN-VOTING-PERIOD    u144)    ;; ~1 day in blocks (144 blocks/day)
(define-constant MAX-VOTING-PERIOD    u1008)   ;; ~7 days in blocks
(define-constant QUORUM-THRESHOLD     u30)     ;; 30% of total vote weight required
(define-constant APPROVAL-THRESHOLD   u51)     ;; 51% approval to pass
(define-constant MAX-DESCRIPTION-LEN  u256)
(define-constant WEIGHT-SCALE         u1000000) ;; 6 decimal places for weight precision

;; ============================================================
;; DATA VARS
;; ============================================================

(define-data-var total-donations     uint u0)
(define-data-var total-disbursed     uint u0)
(define-data-var proposal-count      uint u0)
(define-data-var member-count        uint u0)
(define-data-var total-vote-weight   uint u0)
(define-data-var donations-paused    bool false)
(define-data-var vault-balance       uint u0)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; Tracks member registration and their cumulative donation weight
(define-map members
  { member: principal }
  {
    registered-at:    uint,    ;; block height of registration
    total-donated:    uint,    ;; total STX donated by this member
    vote-weight:      uint,    ;; governance weight (scales with donations)
    proposal-count:   uint,    ;; number of proposals submitted
    is-active:        bool
  }
)

;; Donation records for auditability
(define-map donations
  { donor: principal, index: uint }
  {
    amount:     uint,
    block:      uint,
    note:       (string-ascii 64)
  }
)

(define-map donor-donation-count
  { donor: principal }
  { count: uint }
)

;; Aid proposals submitted by members
(define-map proposals
  { proposal-id: uint }
  {
    proposer:          principal,
    recipient:         principal,
    amount:            uint,
    title:             (string-ascii 64),
    description:       (string-ascii 256),
    votes-for:         uint,
    votes-against:     uint,
    total-weight-cast: uint,
    start-block:       uint,
    end-block:         uint,
    executed:          bool,
    passed:            bool,
    cancelled:         bool
  }
)

;; Per-proposal per-member vote record (prevent double-voting)
(define-map votes
  { proposal-id: uint, voter: principal }
  {
    weight:     uint,
    in-favor:   bool,
    block:      uint
  }
)

;; Disbursement audit trail
(define-map disbursements
  { proposal-id: uint }
  {
    recipient:   principal,
    amount:      uint,
    block:       uint,
    executor:    principal
  }
)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

;; Compute vote weight from total donated amount.
;; Weight = donated / 1-STX-in-microSTX, capped at 10000 units
;; to prevent plutocratic dominance. Every member gets at least 1.
(define-private (compute-weight (donated uint))
  (let (
    (raw-weight (/ donated u1000000))  ;; 1 weight unit per 1 STX (in microSTX)
  )
    (if (> raw-weight u10000)
      u10000
      (if (> raw-weight u0)
        raw-weight
        u1  ;; every registered member gets at least 1 weight unit
      )
    )
  )
)

(define-private (is-member (addr principal))
  (match (map-get? members { member: addr })
    entry (get is-active entry)
    false
  )
)

(define-private (get-vote-weight (addr principal))
  (match (map-get? members { member: addr })
    entry (get vote-weight entry)
    u0
  )
)

(define-private (proposal-is-active (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    p (and
        (not (get executed p))
        (not (get cancelled p))
        (>= stacks-block-height (get start-block p))
        (<= stacks-block-height (get end-block p))
      )
    false
  )
)

(define-private (proposal-voting-ended (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    p (> stacks-block-height (get end-block p))
    false
  )
)

;; Update a member's vote weight after donation changes
(define-private (refresh-member-weight (addr principal))
  (match (map-get? members { member: addr })
    entry
      (let (
        (old-weight  (get vote-weight entry))
        (new-weight  (compute-weight (get total-donated entry)))
        (weight-gain (if (> new-weight old-weight)
                        (- new-weight old-weight)
                        u0))
        (weight-loss (if (> old-weight new-weight)
                        (- old-weight new-weight)
                        u0))
      )
        (map-set members { member: addr }
          (merge entry { vote-weight: new-weight }))
        (var-set total-vote-weight
          (+ (- (var-get total-vote-weight) weight-loss) weight-gain))
        true
      )
    false
  )
)

;; ============================================================
;; PUBLIC - MEMBERSHIP
;; ============================================================

;; Register as a vault member (free; weight starts at 1)
(define-public (register-member)
  (let ((caller tx-sender))
    (asserts! (is-none (map-get? members { member: caller }))
              ERR-ALREADY-MEMBER)
    (map-set members { member: caller }
      {
        registered-at:  stacks-block-height,
        total-donated:  u0,
        vote-weight:    u1,
        proposal-count: u0,
        is-active:      true
      })
    (var-set member-count      (+ (var-get member-count) u1))
    (var-set total-vote-weight (+ (var-get total-vote-weight) u1))
    (ok true)
  )
)

;; Owner can deactivate a malicious member (does not delete their history)
(define-public (deactivate-member (target principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (match (map-get? members { member: target })
      entry
        (begin
          (map-set members { member: target }
            (merge entry { is-active: false, vote-weight: u0 }))
          (var-set total-vote-weight
            (- (var-get total-vote-weight) (get vote-weight entry)))
          (var-set member-count (- (var-get member-count) u1))
          (ok true)
        )
      ERR-NOT-MEMBER
    )
  )
)

;; ============================================================
;; PUBLIC - DONATIONS
;; ============================================================

;; Donate STX to the vault (must be a registered, active member)
(define-public (donate (amount uint) (note (string-ascii 64)))
  (let (
    (caller tx-sender)
    (idx    (default-to u0
               (get count (map-get? donor-donation-count { donor: caller }))))
  )
    (asserts! (not (var-get donations-paused)) ERR-DONATION-PAUSED)
    (asserts! (is-member caller)               ERR-NOT-MEMBER)
    (asserts! (> amount u0)                    ERR-ZERO-AMOUNT)

    ;; Transfer STX from donor to this contract
    (try! (stx-transfer? amount caller (as-contract tx-sender)))

    ;; Record individual donation
    (map-set donations { donor: caller, index: idx }
      { amount: amount, block: stacks-block-height, note: note })
    (map-set donor-donation-count { donor: caller } { count: (+ idx u1) })

    ;; Update member totals
    (match (map-get? members { member: caller })
      entry
        (map-set members { member: caller }
          (merge entry {
            total-donated: (+ (get total-donated entry) amount)
          }))
      false
    )

    ;; Refresh governance weight based on new donation total
    (refresh-member-weight caller)

    ;; Update global counters
    (var-set total-donations (+ (var-get total-donations) amount))
    (var-set vault-balance   (+ (var-get vault-balance)   amount))

    (ok true)
  )
)

;; Allow anonymous (non-member) donations that do NOT grant voting weight
(define-public (donate-anonymous (amount uint))
  (begin
    (asserts! (not (var-get donations-paused)) ERR-DONATION-PAUSED)
    (asserts! (> amount u0)                    ERR-ZERO-AMOUNT)
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    (var-set total-donations (+ (var-get total-donations) amount))
    (var-set vault-balance   (+ (var-get vault-balance)   amount))
    (ok true)
  )
)

;; ============================================================
;; PUBLIC - PROPOSALS
;; ============================================================

;; Submit an aid disbursement proposal
(define-public (submit-proposal
    (recipient     principal)
    (amount        uint)
    (title         (string-ascii 64))
    (description   (string-ascii 256))
    (voting-period uint))
  (let (
    (caller      tx-sender)
    (pid         (+ (var-get proposal-count) u1))
    (start-block stacks-block-height)
    (end-block   (+ stacks-block-height voting-period))
  )
    (asserts! (is-member caller)                              ERR-NOT-MEMBER)
    (asserts! (> amount u0)                                   ERR-ZERO-AMOUNT)
    (asserts! (not (is-eq recipient (as-contract tx-sender))) ERR-INVALID-RECIPIENT)
    (asserts! (>= voting-period MIN-VOTING-PERIOD)            ERR-INVALID-DURATION)
    (asserts! (<= voting-period MAX-VOTING-PERIOD)            ERR-INVALID-DURATION)
    (asserts! (<= amount (var-get vault-balance))             ERR-INSUFFICIENT-FUNDS)

    (map-set proposals { proposal-id: pid }
      {
        proposer:          caller,
        recipient:         recipient,
        amount:            amount,
        title:             title,
        description:       description,
        votes-for:         u0,
        votes-against:     u0,
        total-weight-cast: u0,
        start-block:       start-block,
        end-block:         end-block,
        executed:          false,
        passed:            false,
        cancelled:         false
      })

    ;; Update proposer's proposal count
    (match (map-get? members { member: caller })
      entry
        (map-set members { member: caller }
          (merge entry { proposal-count: (+ (get proposal-count entry) u1) }))
      false
    )

    (var-set proposal-count pid)
    (ok pid)
  )
)

;; Cast a weighted vote on an active proposal
(define-public (vote (proposal-id uint) (in-favor bool))
  (let (
    (caller tx-sender)
    (weight (get-vote-weight caller))
  )
    (asserts! (is-member caller)               ERR-NOT-MEMBER)
    (asserts! (> weight u0)                    ERR-NOT-MEMBER)
    (asserts! (proposal-is-active proposal-id) ERR-PROPOSAL-CLOSED)
    (asserts! (is-none (map-get? votes
                 { proposal-id: proposal-id, voter: caller }))
              ERR-ALREADY-VOTED)

    ;; Record vote
    (map-set votes { proposal-id: proposal-id, voter: caller }
      { weight: weight, in-favor: in-favor, block: stacks-block-height })

    ;; Update proposal tallies
    (match (map-get? proposals { proposal-id: proposal-id })
      p
        (map-set proposals { proposal-id: proposal-id }
          (merge p {
            votes-for:
              (if in-favor
                (+ (get votes-for p) weight)
                (get votes-for p)),
            votes-against:
              (if in-favor
                (get votes-against p)
                (+ (get votes-against p) weight)),
            total-weight-cast:
              (+ (get total-weight-cast p) weight)
          }))
      false
    )

    (ok true)
  )
)

;; Finalize a proposal after its voting window closes.
;; Anyone can call this to settle the outcome on-chain.
(define-public (finalize-proposal (proposal-id uint))
  (let (
    (total-weight (var-get total-vote-weight))
  )
    (asserts! (proposal-voting-ended proposal-id) ERR-VOTING-WINDOW-OPEN)
    (match (map-get? proposals { proposal-id: proposal-id })
      p
        (begin
          (asserts! (not (get executed p))  ERR-PROPOSAL-EXECUTED)
          (asserts! (not (get cancelled p)) ERR-PROPOSAL-CLOSED)

          (let (
            (cast         (get total-weight-cast p))
            (votes-for-p  (get votes-for p))
            ;; quorum check: (cast * 100) / total-weight >= QUORUM-THRESHOLD
            (quorum-met   (if (> total-weight u0)
                             (>= (* cast u100)
                                 (* total-weight QUORUM-THRESHOLD))
                             false))
            ;; approval check: (votes-for * 100) / cast >= APPROVAL-THRESHOLD
            (approved     (and quorum-met
                             (if (> cast u0)
                               (>= (* votes-for-p u100)
                                   (* cast APPROVAL-THRESHOLD))
                               false)))
          )
            (map-set proposals { proposal-id: proposal-id }
              (merge p { passed: approved }))
            (ok approved)
          )
        )
      ERR-PROPOSAL-NOT-FOUND
    )
  )
)

;; Execute a passed + finalized proposal - disburse funds to recipient
(define-public (execute-proposal (proposal-id uint))
  (begin
    (asserts! (proposal-voting-ended proposal-id) ERR-VOTING-WINDOW-OPEN)
    (match (map-get? proposals { proposal-id: proposal-id })
      p
        (begin
          (asserts! (not (get executed p))  ERR-PROPOSAL-EXECUTED)
          (asserts! (not (get cancelled p)) ERR-PROPOSAL-CLOSED)
          (asserts! (get passed p)          ERR-PROPOSAL-REJECTED)
          (asserts! (<= (get amount p) (var-get vault-balance))
                    ERR-INSUFFICIENT-FUNDS)

          ;; Transfer STX to aid recipient
          (try! (as-contract
            (stx-transfer? (get amount p) tx-sender (get recipient p))))

          ;; Mark proposal as executed
          (map-set proposals { proposal-id: proposal-id }
            (merge p { executed: true }))

          ;; Record disbursement for audit trail
          (map-set disbursements { proposal-id: proposal-id }
            {
              recipient: (get recipient p),
              amount:    (get amount p),
              block:     stacks-block-height,
              executor:  tx-sender
            })

          ;; Update global counters
          (var-set vault-balance   (- (var-get vault-balance) (get amount p)))
          (var-set total-disbursed (+ (var-get total-disbursed) (get amount p)))

          (ok true)
        )
      ERR-PROPOSAL-NOT-FOUND
    )
  )
)

;; Proposer or owner can cancel a proposal before or after voting ends
(define-public (cancel-proposal (proposal-id uint))
  (let ((caller tx-sender))
    (match (map-get? proposals { proposal-id: proposal-id })
      p
        (begin
          (asserts!
            (or (is-eq caller CONTRACT-OWNER)
                (is-eq caller (get proposer p)))
            ERR-NOT-OWNER)
          (asserts! (not (get executed p))  ERR-PROPOSAL-EXECUTED)
          (asserts! (not (get cancelled p)) ERR-PROPOSAL-CLOSED)
          (map-set proposals { proposal-id: proposal-id }
            (merge p { cancelled: true }))
          (ok true)
        )
      ERR-PROPOSAL-NOT-FOUND
    )
  )
)

;; ============================================================
;; PUBLIC - ADMIN
;; ============================================================

;; Pause or resume new donations (emergency circuit breaker)
(define-public (set-donations-paused (paused bool))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-OWNER)
    (var-set donations-paused paused)
    (ok true)
  )
)

;; ============================================================
;; READ-ONLY QUERIES
;; ============================================================

(define-read-only (get-vault-stats)
  {
    total-donations:   (var-get total-donations),
    total-disbursed:   (var-get total-disbursed),
    vault-balance:     (var-get vault-balance),
    proposal-count:    (var-get proposal-count),
    member-count:      (var-get member-count),
    total-vote-weight: (var-get total-vote-weight),
    donations-paused:  (var-get donations-paused)
  }
)

(define-read-only (get-member-info (addr principal))
  (map-get? members { member: addr })
)

(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

(define-read-only (get-disbursement (proposal-id uint))
  (map-get? disbursements { proposal-id: proposal-id })
)

(define-read-only (get-donation (donor principal) (index uint))
  (map-get? donations { donor: donor, index: index })
)

(define-read-only (get-donor-donation-count (donor principal))
  (default-to u0
    (get count (map-get? donor-donation-count { donor: donor })))
)

;; Compute the current outcome of a proposal without mutating state
(define-read-only (check-proposal-outcome (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    p
      (let (
        (total-weight (var-get total-vote-weight))
        (cast         (get total-weight-cast p))
        (votes-for-p  (get votes-for p))
        (quorum-met   (if (> total-weight u0)
                         (>= (* cast u100)
                             (* total-weight QUORUM-THRESHOLD))
                         false))
        (approved     (and quorum-met
                        (if (> cast u0)
                          (>= (* votes-for-p u100)
                              (* cast APPROVAL-THRESHOLD))
                          false)))
      )
        (ok {
          quorum-met:              quorum-met,
          approved:                approved,
          total-weight:            total-weight,
          weight-cast:             cast,
          votes-for:               votes-for-p,
          votes-against:           (get votes-against p),
          quorum-threshold-pct:    QUORUM-THRESHOLD,
          approval-threshold-pct:  APPROVAL-THRESHOLD
        })
      )
    ERR-PROPOSAL-NOT-FOUND
  )
)

(define-read-only (is-voting-active (proposal-id uint))
  (ok (proposal-is-active proposal-id))
)

(define-read-only (get-member-vote-weight (addr principal))
  (ok (get-vote-weight addr))
)
