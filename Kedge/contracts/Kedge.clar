;; ============================================================================
;; KEDGE - Advanced Fractionalized NFT Protocol
;; ============================================================================
;; A comprehensive smart contract for fractionalizing high-value NFTs with
;; innovative DeFi capabilities including yield generation, governance rights,
;; automated market making, and cross-chain compatibility preparation.

;; ============================================================================
;; CONSTANTS & ERRORS
;; ============================================================================

;; Contract constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant MAX_FRACTIONS u1000000) ;; Maximum fractions per NFT
(define-constant MIN_FRACTIONS u100)     ;; Minimum fractions per NFT
(define-constant PLATFORM_FEE u250)      ;; 2.5% platform fee (basis points)
(define-constant BASIS_POINTS u10000)    ;; 100% in basis points
(define-constant CONTRACT_VERSION "1.0.0")
(define-constant CONTRACT_NAME "Kedge Fractionalized NFT Protocol")

;; Error codes with descriptive meanings
(define-constant ERR_UNAUTHORIZED (err u100))
(define-constant ERR_NFT_NOT_FOUND (err u101))
(define-constant ERR_ALREADY_FRACTIONALIZED (err u102))
(define-constant ERR_NOT_FRACTIONALIZED (err u103))
(define-constant ERR_INSUFFICIENT_BALANCE (err u104))
(define-constant ERR_INVALID_FRACTION_COUNT (err u105))
(define-constant ERR_INVALID_PRICE (err u106))
(define-constant ERR_BUYOUT_NOT_ACTIVE (err u107))
(define-constant ERR_BUYOUT_THRESHOLD_NOT_MET (err u108))
(define-constant ERR_TRANSFER_FAILED (err u109))
(define-constant ERR_VOTING_PERIOD_ACTIVE (err u110))
(define-constant ERR_PROPOSAL_NOT_FOUND (err u111))
(define-constant ERR_ALREADY_VOTED (err u112))
(define-constant ERR_YIELD_CALCULATION_FAILED (err u113))
(define-constant ERR_INVALID_PARAMETERS (err u114))
(define-constant ERR_CONTRACT_PAUSED (err u115))

;; ============================================================================
;; DATA STRUCTURES
;; ============================================================================

;; Core fractionalized NFT data
(define-map fractionalized-nfts
  { nft-contract: principal, token-id: uint }
  {
    original-owner: principal,
    total-fractions: uint,
    fraction-price: uint,
    is-buyout-active: bool,
    buyout-price: uint,
    buyout-deadline: uint,
    created-at: uint,
    yield-rate: uint, ;; Annual yield rate in basis points
    last-yield-distribution: uint
  }
)

;; Fraction ownership tracking
(define-map fraction-balances
  { owner: principal, nft-contract: principal, token-id: uint }
  {
    balance: uint,
    voting-power: uint,
    last-claim: uint,
    locked-until: uint
  }
)

;; Automated Market Maker pools
(define-map fraction-pools
  { nft-contract: principal, token-id: uint }
  {
    stx-reserve: uint,
    fraction-reserve: uint,
    total-liquidity: uint,
    fee-rate: uint
  }
)

;; Governance proposals
(define-map governance-proposals
  uint ;; proposal-id
  {
    nft-contract: principal,
    token-id: uint,
    proposer: principal,
    title: (string-ascii 100),
    proposal-type: (string-ascii 20),
    target-value: uint,
    votes-for: uint,
    votes-against: uint,
    voting-deadline: uint,
    executed: bool
  }
)

;; User voting records
(define-map user-votes
  { voter: principal, proposal-id: uint }
  { voted: bool, vote-weight: uint }
)

;; Liquidity providers
(define-map liquidity-providers
  { provider: principal, nft-contract: principal, token-id: uint }
  { liquidity-tokens: uint, last-reward-claim: uint }
)

;; ============================================================================
;; DATA VARIABLES
;; ============================================================================

(define-data-var next-proposal-id uint u1)
(define-data-var contract-paused bool false)
(define-data-var total-platform-fees uint u0)
(define-data-var governance-threshold uint u5000) ;; 50% threshold

;; ============================================================================
;; UTILITY FUNCTIONS
;; ============================================================================

;; Get current time using Stacks block height
(define-private (get-current-time)
  stacks-block-height
)

;; Check if contract is active
(define-private (is-contract-active)
  (not (var-get contract-paused))
)

;; Calculate platform fees
(define-private (calculate-fee (amount uint))
  (/ (* amount PLATFORM_FEE) BASIS_POINTS)
)

;; Validate fraction count
(define-private (is-valid-fraction-count (count uint))
  (and (>= count MIN_FRACTIONS) (<= count MAX_FRACTIONS))
)

;; Math utilities
(define-private (min (a uint) (b uint))
  (if (< a b) a b)
)

(define-private (max (a uint) (b uint))
  (if (> a b) a b)
)

;; Calculate swap output using constant product formula
(define-private (calculate-swap-output (input uint) (input-reserve uint) (output-reserve uint))
  (if (or (is-eq input-reserve u0) (is-eq input u0))
    u0
    (let ((numerator (* input output-reserve))
          (denominator (+ input-reserve input)))
      (/ numerator denominator)
    )
  )
)

;; Simple liquidity calculation
(define-private (calculate-initial-liquidity (stx-amount uint) (fraction-amount uint))
  (if (or (is-eq stx-amount u0) (is-eq fraction-amount u0))
    u0
    (/ (+ stx-amount fraction-amount) u2) ;; Simple average for initial liquidity
  )
)

;; Calculate yield for a given period
(define-private (calculate-yield (balance uint) (yield-rate uint) (time-period uint))
  (if (is-eq balance u0)
    u0
    (let ((annual-yield (/ (* balance yield-rate) BASIS_POINTS))
          (blocks-per-year u52560)) ;; Approximate blocks per year
      (/ (* annual-yield time-period) blocks-per-year)
    )
  )
)

;; ============================================================================
;; CORE FRACTIONALIZATION FUNCTIONS
;; ============================================================================

;; Fractionalize an NFT into tradeable pieces
(define-public (fractionalize-nft 
  (nft-contract principal) 
  (token-id uint) 
  (fraction-count uint) 
  (initial-price uint)
  (yield-rate uint))
  (let ((nft-key { nft-contract: nft-contract, token-id: token-id })
        (current-time (get-current-time)))
    
    ;; Validation
    (asserts! (is-contract-active) ERR_CONTRACT_PAUSED)
    (asserts! (is-valid-fraction-count fraction-count) ERR_INVALID_FRACTION_COUNT)
    (asserts! (> initial-price u0) ERR_INVALID_PRICE)
    (asserts! (<= yield-rate u2000) ERR_INVALID_PARAMETERS) ;; Max 20% yield
    (asserts! (is-none (map-get? fractionalized-nfts nft-key)) ERR_ALREADY_FRACTIONALIZED)
    
    ;; Create fractionalized NFT record
    (map-set fractionalized-nfts nft-key {
      original-owner: tx-sender,
      total-fractions: fraction-count,
      fraction-price: initial-price,
      is-buyout-active: false,
      buyout-price: u0,
      buyout-deadline: u0,
      created-at: current-time,
      yield-rate: yield-rate,
      last-yield-distribution: current-time
    })
    
    ;; Assign all fractions to original owner
    (map-set fraction-balances 
      { owner: tx-sender, nft-contract: nft-contract, token-id: token-id }
      {
        balance: fraction-count,
        voting-power: fraction-count,
        last-claim: current-time,
        locked-until: u0
      })
    
    ;; Initialize AMM pool
    (map-set fraction-pools nft-key {
      stx-reserve: u0,
      fraction-reserve: u0,
      total-liquidity: u0,
      fee-rate: u300 ;; 3% trading fee
    })
    
    (print {
      event: "nft-fractionalized",
      nft-contract: nft-contract,
      token-id: token-id,
      fractions: fraction-count,
      owner: tx-sender
    })
    
    (ok fraction-count)
  )
)

;; ============================================================================
;; FRACTION TRADING FUNCTIONS
;; ============================================================================

;; Transfer fractions between users
(define-public (transfer-fractions 
  (nft-contract principal) 
  (token-id uint) 
  (recipient principal) 
  (amount uint))
  (let ((sender-key { owner: tx-sender, nft-contract: nft-contract, token-id: token-id })
        (recipient-key { owner: recipient, nft-contract: nft-contract, token-id: token-id })
        (sender-balance (default-to 
          { balance: u0, voting-power: u0, last-claim: u0, locked-until: u0 }
          (map-get? fraction-balances sender-key)))
        (recipient-balance (default-to 
          { balance: u0, voting-power: u0, last-claim: u0, locked-until: u0 }
          (map-get? fraction-balances recipient-key))))
    
    (asserts! (is-contract-active) ERR_CONTRACT_PAUSED)
    (asserts! (>= (get balance sender-balance) amount) ERR_INSUFFICIENT_BALANCE)
    (asserts! (< (get-current-time) (get locked-until sender-balance)) ERR_INVALID_PARAMETERS)
    
    ;; Update sender balance
    (map-set fraction-balances sender-key {
      balance: (- (get balance sender-balance) amount),
      voting-power: (- (get voting-power sender-balance) amount),
      last-claim: (get last-claim sender-balance),
      locked-until: (get locked-until sender-balance)
    })
    
    ;; Update recipient balance
    (map-set fraction-balances recipient-key {
      balance: (+ (get balance recipient-balance) amount),
      voting-power: (+ (get voting-power recipient-balance) amount),
      last-claim: (get-current-time),
      locked-until: u0
    })
    
    (print {
      event: "fractions-transferred",
      from: tx-sender,
      to: recipient,
      amount: amount
    })
    
    (ok true)
  )
)

;; ============================================================================
;; AUTOMATED MARKET MAKER FUNCTIONS
;; ============================================================================

;; Add liquidity to AMM pool
(define-public (add-liquidity 
  (nft-contract principal) 
  (token-id uint) 
  (stx-amount uint) 
  (fraction-amount uint))
  (let ((pool-key { nft-contract: nft-contract, token-id: token-id })
        (pool-data (unwrap! (map-get? fraction-pools pool-key) ERR_NFT_NOT_FOUND))
        (provider-key { provider: tx-sender, nft-contract: nft-contract, token-id: token-id })
        (current-liquidity (get total-liquidity pool-data)))
    
    (asserts! (is-contract-active) ERR_CONTRACT_PAUSED)
    (asserts! (> stx-amount u0) ERR_INVALID_PARAMETERS)
    (asserts! (> fraction-amount u0) ERR_INVALID_PARAMETERS)
    
    ;; Calculate liquidity tokens
    (let ((liquidity-tokens (if (is-eq current-liquidity u0)
                              (calculate-initial-liquidity stx-amount fraction-amount)
                              (min 
                                (/ (* stx-amount current-liquidity) (max (get stx-reserve pool-data) u1))
                                (/ (* fraction-amount current-liquidity) (max (get fraction-reserve pool-data) u1))))))
      
      ;; Update pool reserves
      (map-set fraction-pools pool-key {
        stx-reserve: (+ (get stx-reserve pool-data) stx-amount),
        fraction-reserve: (+ (get fraction-reserve pool-data) fraction-amount),
        total-liquidity: (+ current-liquidity liquidity-tokens),
        fee-rate: (get fee-rate pool-data)
      })
      
      ;; Update provider liquidity
      (map-set liquidity-providers provider-key {
        liquidity-tokens: (+ 
          (default-to u0 (get liquidity-tokens (map-get? liquidity-providers provider-key))) 
          liquidity-tokens),
        last-reward-claim: (get-current-time)
      })
      
      (print {
        event: "liquidity-added",
        provider: tx-sender,
        stx-amount: stx-amount,
        fraction-amount: fraction-amount,
        liquidity-tokens: liquidity-tokens
      })
      
      (ok liquidity-tokens)
    )
  )
)

;; Swap STX for fractions
(define-public (swap-stx-for-fractions 
  (nft-contract principal) 
  (token-id uint) 
  (stx-amount uint) 
  (min-fractions-out uint))
  (let ((pool-key { nft-contract: nft-contract, token-id: token-id })
        (pool-data (unwrap! (map-get? fraction-pools pool-key) ERR_NFT_NOT_FOUND))
        (fee (calculate-fee stx-amount))
        (stx-after-fee (- stx-amount fee))
        (fractions-out (calculate-swap-output 
                        stx-after-fee 
                        (get stx-reserve pool-data) 
                        (get fraction-reserve pool-data))))
    
    (asserts! (is-contract-active) ERR_CONTRACT_PAUSED)
    (asserts! (>= fractions-out min-fractions-out) ERR_INVALID_PARAMETERS)
    (asserts! (> (get fraction-reserve pool-data) fractions-out) ERR_INSUFFICIENT_BALANCE)
    
    ;; Update pool reserves
    (map-set fraction-pools pool-key {
      stx-reserve: (+ (get stx-reserve pool-data) stx-after-fee),
      fraction-reserve: (- (get fraction-reserve pool-data) fractions-out),
      total-liquidity: (get total-liquidity pool-data),
      fee-rate: (get fee-rate pool-data)
    })
    
    ;; Update platform fees
    (var-set total-platform-fees (+ (var-get total-platform-fees) fee))
    
    ;; Update user's fraction balance
    (let ((user-key { owner: tx-sender, nft-contract: nft-contract, token-id: token-id })
          (current-balance (default-to 
            { balance: u0, voting-power: u0, last-claim: u0, locked-until: u0 }
            (map-get? fraction-balances user-key))))
      
      (map-set fraction-balances user-key {
        balance: (+ (get balance current-balance) fractions-out),
        voting-power: (+ (get voting-power current-balance) fractions-out),
        last-claim: (get-current-time),
        locked-until: (get locked-until current-balance)
      })
    )
    
    (print {
      event: "swap-executed",
      user: tx-sender,
      stx-in: stx-amount,
      fractions-out: fractions-out,
      fee: fee
    })
    
    (ok fractions-out)
  )
)

;; ============================================================================
;; GOVERNANCE FUNCTIONS
;; ============================================================================

;; Create a governance proposal
(define-public (create-proposal 
  (nft-contract principal) 
  (token-id uint) 
  (title (string-ascii 100)) 
  (proposal-type (string-ascii 20)) 
  (target-value uint))
  (let ((proposal-id (var-get next-proposal-id))
        (user-balance (get balance (default-to 
          { balance: u0, voting-power: u0, last-claim: u0, locked-until: u0 }
          (map-get? fraction-balances { owner: tx-sender, nft-contract: nft-contract, token-id: token-id })))))
    
    (asserts! (is-contract-active) ERR_CONTRACT_PAUSED)
    (asserts! (> user-balance u0) ERR_UNAUTHORIZED)
    
    ;; Create proposal
    (map-set governance-proposals proposal-id {
      nft-contract: nft-contract,
      token-id: token-id,
      proposer: tx-sender,
      title: title,
      proposal-type: proposal-type,
      target-value: target-value,
      votes-for: u0,
      votes-against: u0,
      voting-deadline: (+ (get-current-time) u1440), ;; 1440 blocks (~24 hours)
      executed: false
    })
    
    ;; Increment proposal counter
    (var-set next-proposal-id (+ proposal-id u1))
    
    (print {
      event: "proposal-created",
      proposal-id: proposal-id,
      proposer: tx-sender,
      title: title
    })
    
    (ok proposal-id)
  )
)

;; Vote on a proposal
(define-public (vote-on-proposal (proposal-id uint) (vote-for bool))
  (let ((proposal (unwrap! (map-get? governance-proposals proposal-id) ERR_PROPOSAL_NOT_FOUND))
        (voter-key { voter: tx-sender, proposal-id: proposal-id })
        (user-voting-power (get voting-power (default-to 
          { balance: u0, voting-power: u0, last-claim: u0, locked-until: u0 }
          (map-get? fraction-balances { 
            owner: tx-sender, 
            nft-contract: (get nft-contract proposal), 
            token-id: (get token-id proposal) 
          })))))
    
    (asserts! (is-contract-active) ERR_CONTRACT_PAUSED)
    (asserts! (< (get-current-time) (get voting-deadline proposal)) ERR_VOTING_PERIOD_ACTIVE)
    (asserts! (is-none (map-get? user-votes voter-key)) ERR_ALREADY_VOTED)
    (asserts! (> user-voting-power u0) ERR_INSUFFICIENT_BALANCE)
    
    ;; Record vote
    (map-set user-votes voter-key { voted: true, vote-weight: user-voting-power })
    
    ;; Update proposal vote counts
    (map-set governance-proposals proposal-id
      (merge proposal {
        votes-for: (if vote-for (+ (get votes-for proposal) user-voting-power) (get votes-for proposal)),
        votes-against: (if vote-for (get votes-against proposal) (+ (get votes-against proposal) user-voting-power))
      }))
    
    (print {
      event: "vote-cast",
      proposal-id: proposal-id,
      voter: tx-sender,
      vote-for: vote-for,
      weight: user-voting-power
    })
    
    (ok true)
  )
)

;; ============================================================================
;; YIELD FUNCTIONS
;; ============================================================================

;; Claim accumulated yield
(define-public (claim-yield (nft-contract principal) (token-id uint))
  (let ((user-key { owner: tx-sender, nft-contract: nft-contract, token-id: token-id })
        (user-balance (unwrap! (map-get? fraction-balances user-key) ERR_INSUFFICIENT_BALANCE))
        (nft-data (unwrap! (map-get? fractionalized-nfts { nft-contract: nft-contract, token-id: token-id }) ERR_NFT_NOT_FOUND))
        (time-since-claim (- (get-current-time) (get last-claim user-balance)))
        (yield-amount (calculate-yield (get balance user-balance) (get yield-rate nft-data) time-since-claim)))
    
    (asserts! (is-contract-active) ERR_CONTRACT_PAUSED)
    (asserts! (> yield-amount u0) ERR_YIELD_CALCULATION_FAILED)
    
    ;; Update user's last claim
    (map-set fraction-balances user-key
      (merge user-balance { last-claim: (get-current-time) }))
    
    (print {
      event: "yield-claimed",
      user: tx-sender,
      amount: yield-amount,
      nft-contract: nft-contract,
      token-id: token-id
    })
    
    (ok yield-amount)
  )
)

;; ============================================================================
;; BUYOUT FUNCTIONS
;; ============================================================================

;; Initiate buyout process
(define-public (initiate-buyout 
  (nft-contract principal) 
  (token-id uint) 
  (buyout-price uint))
  (let ((nft-key { nft-contract: nft-contract, token-id: token-id })
        (nft-data (unwrap! (map-get? fractionalized-nfts nft-key) ERR_NFT_NOT_FOUND))
        (user-balance (get balance (default-to 
          { balance: u0, voting-power: u0, last-claim: u0, locked-until: u0 }
          (map-get? fraction-balances { owner: tx-sender, nft-contract: nft-contract, token-id: token-id }))))
        (required-fractions (/ (get total-fractions nft-data) u4))) ;; Need 25%
    
    (asserts! (is-contract-active) ERR_CONTRACT_PAUSED)
    (asserts! (>= user-balance required-fractions) ERR_INSUFFICIENT_BALANCE)
    (asserts! (not (get is-buyout-active nft-data)) ERR_BUYOUT_NOT_ACTIVE)
    (asserts! (> buyout-price u0) ERR_INVALID_PRICE)
    
    ;; Activate buyout
    (map-set fractionalized-nfts nft-key
      (merge nft-data {
        is-buyout-active: true,
        buyout-price: buyout-price,
        buyout-deadline: (+ (get-current-time) u2160) ;; ~36 hours
      }))
    
    (print {
      event: "buyout-initiated",
      initiator: tx-sender,
      nft-contract: nft-contract,
      token-id: token-id,
      buyout-price: buyout-price
    })
    
    (ok true)
  )
)

;; ============================================================================
;; VIEW FUNCTIONS
;; ============================================================================

;; Get fractionalized NFT information
(define-read-only (get-nft-info (nft-contract principal) (token-id uint))
  (map-get? fractionalized-nfts { nft-contract: nft-contract, token-id: token-id })
)

;; Get user's fraction balance
(define-read-only (get-user-balance (owner principal) (nft-contract principal) (token-id uint))
  (map-get? fraction-balances { owner: owner, nft-contract: nft-contract, token-id: token-id })
)

;; Get AMM pool information
(define-read-only (get-pool-info (nft-contract principal) (token-id uint))
  (map-get? fraction-pools { nft-contract: nft-contract, token-id: token-id })
)

;; Get governance proposal
(define-read-only (get-proposal (proposal-id uint))
  (map-get? governance-proposals proposal-id)
)

;; Get current swap rate
(define-read-only (get-swap-rate (nft-contract principal) (token-id uint))
  (match (map-get? fraction-pools { nft-contract: nft-contract, token-id: token-id })
    pool-data (if (> (get stx-reserve pool-data) u0)
                 (some (/ (get fraction-reserve pool-data) (get stx-reserve pool-data)))
                 none)
    none
  )
)

;; Calculate claimable yield
(define-read-only (get-claimable-yield (owner principal) (nft-contract principal) (token-id uint))
  (match (map-get? fraction-balances { owner: owner, nft-contract: nft-contract, token-id: token-id })
    user-balance 
      (match (map-get? fractionalized-nfts { nft-contract: nft-contract, token-id: token-id })
        nft-data
          (let ((time-since-claim (- (get-current-time) (get last-claim user-balance))))
            (some (calculate-yield (get balance user-balance) (get yield-rate nft-data) time-since-claim)))
        none)
    none
  )
)

;; Get contract metadata
(define-read-only (get-contract-info)
  {
    name: CONTRACT_NAME,
    version: CONTRACT_VERSION,
    owner: CONTRACT_OWNER,
    total-platform-fees: (var-get total-platform-fees),
    is-paused: (var-get contract-paused),
    governance-threshold: (var-get governance-threshold)
  }
)

;; ============================================================================
;; ADMIN FUNCTIONS
;; ============================================================================

;; Emergency pause/unpause contract
(define-public (toggle-contract-pause)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set contract-paused (not (var-get contract-paused)))
    (ok (var-get contract-paused))
  )
)

;; Update governance threshold
(define-public (update-governance-threshold (new-threshold uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (<= new-threshold u10000) ERR_INVALID_PARAMETERS)
    (var-set governance-threshold new-threshold)
    (ok new-threshold)
  )
)

;; Withdraw platform fees
(define-public (withdraw-platform-fees)
  (let ((fee-amount (var-get total-platform-fees)))
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (> fee-amount u0) ERR_INSUFFICIENT_BALANCE)
    
    ;; Reset platform fees
    (var-set total-platform-fees u0)
    
    (print { event: "fees-withdrawn", amount: fee-amount })
    (ok fee-amount)
  )
)