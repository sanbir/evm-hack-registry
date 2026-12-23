// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

// =============================================================================
//  LEND H-18 — incorrect `srcEid` check in LendStorage.borrowWithInterest
//  (sherlock 2025-05-lend-audit-contest, LendStorage.sol L478-503 @ 713372a1).
//
//  On the source chain (Chain A), a cross-chain borrow record is stored with
//  `srcEid = ChainB` and `destEid = ChainA (= currentEid)`. The original borrowWithInterest
//  filtered the borrower's cross-chain borrows with `borrows[i].srcEid == currentEid`,
//  which is never true on Chain A (srcEid is ChainB), so every real cross-chain
//  borrow was skipped and the debt read as 0. This patched copy filters on
//  `destEid == currentEid`, so the debt is counted and the account can be liquidated.
//
//  PATCHED COPY: borrowWithInterest now filters on destEid (see fix.diff). The lToken interest index
//  and the liquidation gate are faithful minimal doubles.
// =============================================================================

interface LTokenInterface {
    function borrowIndex() external view returns (uint256);
}

/*//////////////////////////////////////////////////////////////
        Minimal lToken exposing the borrow interest index
//////////////////////////////////////////////////////////////*/
contract LToken {
    uint256 public borrowIndex;

    constructor(uint256 _index) {
        borrowIndex = _index;
    }
}

/*//////////////////////////////////////////////////////////////
        Minimal ERC20 (the borrowed asset)
//////////////////////////////////////////////////////////////*/
contract Token {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amt) external {
        balanceOf[to] += amt;
    }

    function transferFrom(address f, address to, uint256 amt) external returns (bool) {
        balanceOf[f] -= amt;
        balanceOf[to] += amt;
        return true;
    }

    function transfer(address to, uint256 amt) external returns (bool) {
        balanceOf[msg.sender] -= amt;
        balanceOf[to] += amt;
        return true;
    }
}

/*//////////////////////////////////////////////////////////////
   LendStorage — PATCHED. borrowWithInterest filters cross-chain
   borrows with `destEid == currentEid`, which is how the source
   chain stores them, so real cross-chain debt is counted.
//////////////////////////////////////////////////////////////*/
contract LendStorage {
    struct Borrow {
        uint256 srcEid; // Source chain's layer zero endpoint id
        uint256 destEid; // Destination chain's layer zero endpoint id
        uint256 principle; // Borrowed token amount
        uint256 borrowIndex;
        address borrowedlToken;
        address srcToken;
    }

    uint256 public currentEid;
    mapping(address => address) public lTokenToUnderlying;
    mapping(address => mapping(address => Borrow[])) public crossChainBorrows;
    mapping(address => mapping(address => Borrow[])) public crossChainCollaterals;

    function setCurrentEid(uint256 e) external {
        currentEid = e;
    }

    function setLTokenToUnderlying(address l, address u) external {
        lTokenToUnderlying[l] = u;
    }

    function pushCrossChainBorrow(address borrower, address token, Borrow calldata b) external {
        crossChainBorrows[borrower][token].push(b);
    }

    function borrowWithInterest(address borrower, address _lToken) public view returns (uint256) {
        address _token = lTokenToUnderlying[_lToken];
        uint256 borrowedAmount;

        Borrow[] memory borrows = crossChainBorrows[borrower][_token];
        Borrow[] memory collaterals = crossChainCollaterals[borrower][_token];

        require(borrows.length == 0 || collaterals.length == 0, "Invariant violated: both mappings populated");
        // Only one mapping should be populated:
        if (borrows.length > 0) {
            for (uint256 i = 0; i < borrows.length; i++) {
                // FIX: on the source chain a borrow record is stored with
                // destEid == currentEid (srcEid is the other chain), so filter on
                // destEid — every real cross-chain borrow is now counted.
                if (borrows[i].destEid == currentEid) {
                    borrowedAmount +=
                        (borrows[i].principle * LTokenInterface(_lToken).borrowIndex()) / borrows[i].borrowIndex;
                }
            }
        } else {
            for (uint256 i = 0; i < collaterals.length; i++) {
                // Only include a cross-chain collateral borrow if it originated locally.
                if (collaterals[i].destEid == currentEid && collaterals[i].srcEid == currentEid) {
                    borrowedAmount +=
                        (collaterals[i].principle * LTokenInterface(_lToken).borrowIndex()) / collaterals[i].borrowIndex;
                }
            }
        }
        return borrowedAmount;
    }
}

/*//////////////////////////////////////////////////////////////
   LendStorageFixed — mitigation: filter by destEid == currentEid,
   which is how borrow records are actually stored on the source chain.
//////////////////////////////////////////////////////////////*/
contract LendStorageFixed {
    struct Borrow {
        uint256 srcEid;
        uint256 destEid;
        uint256 principle;
        uint256 borrowIndex;
        address borrowedlToken;
        address srcToken;
    }

    uint256 public currentEid;
    mapping(address => address) public lTokenToUnderlying;
    mapping(address => mapping(address => Borrow[])) public crossChainBorrows;

    function setCurrentEid(uint256 e) external {
        currentEid = e;
    }

    function setLTokenToUnderlying(address l, address u) external {
        lTokenToUnderlying[l] = u;
    }

    function pushCrossChainBorrow(address borrower, address token, Borrow calldata b) external {
        crossChainBorrows[borrower][token].push(b);
    }

    function borrowWithInterest(address borrower, address _lToken) public view returns (uint256) {
        address _token = lTokenToUnderlying[_lToken];
        uint256 borrowedAmount;
        Borrow[] memory borrows = crossChainBorrows[borrower][_token];
        for (uint256 i = 0; i < borrows.length; i++) {
            if (borrows[i].destEid == currentEid) {
                // FIX: records store destEid as the current (source) chain id
                borrowedAmount +=
                    (borrows[i].principle * LTokenInterface(_lToken).borrowIndex()) / borrows[i].borrowIndex;
            }
        }
        return borrowedAmount;
    }
}

/*//////////////////////////////////////////////////////////////
   Liquidator — seizes the borrower's held debt tokens only if the
   reported cross-chain debt is non-zero. With the bug it reads 0 and
   never liquidates, so the underwater borrower keeps the funds.
//////////////////////////////////////////////////////////////*/
contract Liquidator {
    LendStorage public immutable store;
    Token public immutable token;

    constructor(LendStorage _store, Token _token) {
        store = _store;
        token = _token;
    }

    // Returns true if a liquidation was performed.
    function tryLiquidate(address borrower, address lToken, address seizeTo) external returns (bool) {
        uint256 debt = store.borrowWithInterest(borrower, lToken);
        if (debt == 0) {
            return false; // account looks healthy — no liquidation
        }
        // Underwater: claw back the outstanding borrow.
        token.transferFrom(borrower, seizeTo, debt);
        return true;
    }
}

/*//////////////////////////////////////////////////////////////
   Exploit — an underwater cross-chain borrower tries to evade liquidation.
   The borrow record is stored (srcEid = ChainB, destEid = ChainA =
   currentEid); on the original code borrowWithInterest returns 0 on
   Chain A, so the liquidator skips and the attacker keeps the principal.
//////////////////////////////////////////////////////////////*/
contract Exploit {
    address internal constant SINK = 0x000000000000000000000000000000000000D00d; // kept-funds sink

    uint256 internal constant CHAIN_A = 1; // current (source) chain
    uint256 internal constant CHAIN_B = 2; // destination chain
    uint256 internal constant PRINCIPAL = 1_000e18;
    uint256 internal constant INDEX = 1e18;

    Token public token;
    LToken public lToken;
    LendStorage public store;
    Liquidator public liquidator;

    function run() external payable {
        token = new Token();
        lToken = new LToken(INDEX);
        store = new LendStorage();
        liquidator = new Liquidator(store, token);

        store.setCurrentEid(CHAIN_A);
        store.setLTokenToUnderlying(address(lToken), address(token));

        // Cross-chain borrow record as stored on Chain A: srcEid = ChainB, destEid = ChainA.
        store.pushCrossChainBorrow(
            address(this),
            address(token),
            LendStorage.Borrow({
                srcEid: CHAIN_B,
                destEid: CHAIN_A,
                principle: PRINCIPAL,
                borrowIndex: INDEX,
                borrowedlToken: address(lToken),
                srcToken: address(token)
            })
        );

        // The attacker is holding the borrowed principal and is underwater.
        token.mint(address(this), PRINCIPAL);

        // Liquidation attempt: seized debt goes to the liquidator, not the kept-funds sink.
        liquidator.tryLiquidate(address(this), address(lToken), address(liquidator));

        // Route whatever the borrower kept to the sink (measured profit): 0 once the debt is seized.
        token.transfer(SINK, token.balanceOf(address(this)));
    }
}
