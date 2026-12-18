// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import "forge-std/Test.sol";

// Patch verification for the CoreVault / InsurancePool redemption drain (BNB Chain, 2026-11-03).
//
// CoreVault prices principal redemptions with OracleLib.getAccountingPrices, a public function
// of the external library OracleLib at 0xB5ec...77dE that CoreVault and its logic facet
// DELEGATECALL. Its WBNB leg pushed the live Pancake spot into wbnbAvgWindow (one sample per
// 3 minutes, written by whoever calls first) and returned the window average. The attack
// dumps 195,000 flash-borrowed WBNB into the USDT/WBNB pair, calls CoreVault.getWbnbPerUsd()
// so the dumped spot becomes one of the three samples, and redeems: the average is ~33x the
// market rate and InsurancePool pays 260.22 BNB for a 5,480 USD position.
//
// The patch (patch/src/src/core/OracleLib.sol) takes the WBNB accounting price from the
// Pancake cumulative-price TWAP that OracleLib already maintains (updateWbnbTwap, >= 30
// minutes) instead of the caller-written spot samples. patch/build-runtime.py compiles it from
// the verified input and writes patch/runtime/<lib>.hex, which this test etches over the
// library, so every contract that delegatecalls OracleLib is patched at once.
//
// Run offline: _shared/run_poc.sh 2026-11-CoreVault_exp -vv

interface ICoreVaultPrices {
    function getWbnbPerUsd() external returns (uint256);
}

interface IPositionHolder {
    // The attacker's pre-existing position holder: withdraw(vault, pid) calls
    // vault.redeemPrincipal(pid) and forwards the BNB to the caller.
    function withdraw(address vault, uint256 positionId) external;
}

interface IPancakePairLike {
    function sync() external;
}

interface IPancakeRouterLike {
    function swapExactTokensForTokens(uint256, uint256, address[] calldata, address, uint256)
        external
        returns (uint256[] memory);
}

interface IERC20Like {
    function approve(address, uint256) external returns (bool);
}

contract CoreVaultPatchTest is Test {
    address internal constant ATTACKER = 0xD3565b191b28B49Cc517189B984dacDB1FF05304;
    address internal constant INSURANCE = 0xf40E0d525003FB6C6a9a7D79734a87a465053Df1;
    address internal constant VAULT = 0x302f5084Ba0e4a2D4de5E6bC5Dd5247028F5D674;
    address internal constant ORACLE_LIB = 0xB5ecBa5212b0298DE25537B817dE9Da870Ab77dE;
    address internal constant HOLDER = 0xD9c2E4F19746B4617aD658152ADaA306c47EF86b;
    address internal constant PAIR = 0x16b9a82891338f9bA80E2D6970FddA79D1eb0daE; // Pancake USDT/WBNB
    address internal constant ROUTER = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
    address internal constant WBNB = 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c;
    address internal constant USDT = 0x55d398326f99059fF775485246999027B3197955;

    // CoreVault's OracleState starts at slot 4; wbnbAvgWindow = slots 24 (lastTs|filled) to 27.
    uint256 internal constant WBNB_WINDOW_SLOT = 24;
    uint256 internal constant WBNB_TWAP_SLOT = 15; // wbnbTwapPerUsd

    string constant PATCHED_RUNTIME = "patch/runtime/0xb5ecba5212b0298de25537b817de9da870ab77de.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 131_507_809);
        vm.label(VAULT, "CoreVault");
        vm.label(ORACLE_LIB, "OracleLib");
        vm.label(INSURANCE, "InsurancePool");
        vm.label(HOLDER, "Position holder");
    }

    function _applyPatch() internal {
        vm.etch(ORACLE_LIB, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The incident creation, exactly as test/CoreVault_exp.sol runs it (attacker as sender and origin).
    function _create() internal returns (address deployed) {
        bytes memory initCode = vm.parseBytes(vm.readFile("test/creation.hex"));
        vm.prank(ATTACKER, ATTACKER);
        assembly {
            deployed := create(0, add(initCode, 0x20), mload(initCode))
        }
    }

    /// Average of the three stored WBNB-per-USD samples (the market rate before the attack).
    function _windowAverage() internal view returns (uint256) {
        uint256 head = uint256(vm.load(VAULT, bytes32(WBNB_WINDOW_SLOT)));
        uint256 filled = (head >> 32) & 0xff;
        uint256 sum;
        for (uint256 i = 1; i <= 3; i++) {
            sum += uint256(vm.load(VAULT, bytes32(WBNB_WINDOW_SLOT + i)));
        }
        return sum / filled;
    }

    /// Let the patched OracleLib take its first cumulative-price snapshot, then let 31 minutes
    /// pass (the pair's cumulative price advances at the unchanged reserves).
    function _warmTwap() internal {
        ICoreVaultPrices(VAULT).getWbnbPerUsd(); // first call: snapshot only, TWAP still 0
        vm.warp(block.timestamp + 31 minutes);
        vm.roll(block.number + 620);
        IPancakePairLike(PAIR).sync();
    }

    function _dumpWbnb(uint256 amount) internal {
        deal(WBNB, address(this), amount);
        IERC20Like(WBNB).approve(ROUTER, amount);
        address[] memory path = new address[](2);
        path[0] = WBNB;
        path[1] = USDT;
        IPancakeRouterLike(ROUTER).swapExactTokensForTokens(amount, 0, path, address(this), block.timestamp);
    }

    // ---------------------------------------------------------------- control

    /// Control: on the original OracleLib the creation pays the attacker 160.26 BNB.
    function test_vulnerable_redeemsAtDumpedSpot() public {
        uint256 fair = _windowAverage();
        uint256 attackerBefore = ATTACKER.balance;
        uint256 poolBefore = INSURANCE.balance;

        address deployed = _create();
        assertTrue(deployed != address(0), "creation succeeds");

        uint256 gain = ATTACKER.balance - attackerBefore;
        uint256 loss = poolBefore - INSURANCE.balance;
        emit log_named_decimal_uint("fair WBNB per USD (stored window avg)", fair, 18);
        emit log_named_decimal_uint("dumped spot written as sample2", uint256(vm.load(VAULT, bytes32(WBNB_WINDOW_SLOT + 3))), 18);
        emit log_named_decimal_uint("window average used for the redemption", _windowAverage(), 18);
        emit log_named_decimal_uint("attacker BNB gained", gain, 18);
        emit log_named_decimal_uint("InsurancePool BNB lost", loss, 18);
        assertApproxEqAbs(gain, 160.2578 ether, 0.01 ether, "attacker profit");
        assertGt(loss, 259 ether, "pool pays the inflated redemption");
        assertGt(_windowAverage(), fair * 30, "accounting average is ~33x the market rate");
    }

    /// Control: on the original OracleLib a WBNB dump moves the accounting price by ~33x.
    function test_vulnerable_spotDumpMovesAccountingPrice() public {
        // The last stored sample is 280 s old, so this call pushes the undisturbed spot.
        uint256 before = ICoreVaultPrices(VAULT).getWbnbPerUsd();
        // After the 3-minute sampling interval the next caller writes the next sample.
        vm.warp(block.timestamp + 3 minutes);
        vm.roll(block.number + 60);
        _dumpWbnb(195_000 ether);
        uint256 afterDump = ICoreVaultPrices(VAULT).getWbnbPerUsd();
        emit log_named_decimal_uint("vulnerable: WBNB per USD before dump", before, 18);
        emit log_named_decimal_uint("vulnerable: WBNB per USD after dump", afterDump, 18);
        assertGt(afterDump, before * 30, "one dumped sample moves the average ~33x");
    }

    // ---------------------------------------------------------------- patched

    /// Patched, same block and state as the incident: the WBNB TWAP has never been initialized
    /// (wbnbTwapLastUpdate = 0), so the accounting price is 0. The exploit reads it through
    /// getWbnbPerUsd() after the dump and its own sanity check reverts ("wtf here") before it
    /// redeems; a redemption at this state reverts with CoreVault_PriceUnavailable.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        assertEq(uint256(vm.load(VAULT, bytes32(WBNB_TWAP_SLOT))), 0, "no WBNB TWAP at the fork block");
        uint256 attackerBefore = ATTACKER.balance;
        uint256 poolBefore = INSURANCE.balance;

        address deployed = _create();

        emit log_named_decimal_uint("patched: attacker BNB gained", ATTACKER.balance - attackerBefore, 18);
        emit log_named_decimal_uint("patched: InsurancePool BNB lost", poolBefore - INSURANCE.balance, 18);
        assertEq(deployed, address(0), "creation reverts");
        assertEq(ATTACKER.balance, attackerBefore, "attacker gains nothing");
        assertEq(INSURANCE.balance, poolBefore, "InsurancePool keeps its BNB");

        // The redemption itself, at the same state, refuses to price the position.
        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(abi.encodeWithSignature("CoreVault_PriceUnavailable()"));
        IPositionHolder(HOLDER).withdraw(VAULT, 0);
    }

    /// Patched, with a live 31-minute TWAP: the same creation now redeems at the market rate, the
    /// dump's swap fees are not recovered and the flash loan cannot be repaid, so it reverts.
    function test_patched_exploitBlockedWithLiveTwap() public {
        _applyPatch();
        _warmTwap();
        uint256 attackerBefore = ATTACKER.balance;
        uint256 poolBefore = INSURANCE.balance;

        address deployed = _create();

        emit log_named_decimal_uint("patched+TWAP: attacker BNB gained", ATTACKER.balance - attackerBefore, 18);
        emit log_named_decimal_uint("patched+TWAP: InsurancePool BNB lost", poolBefore - INSURANCE.balance, 18);
        assertEq(deployed, address(0), "creation reverts");
        assertEq(ATTACKER.balance, attackerBefore, "attacker gains nothing");
        assertEq(INSURANCE.balance, poolBefore, "InsurancePool keeps its BNB");
    }

    /// Patched: the accounting price is the 31-minute TWAP (= the market rate) and a 195,000 WBNB
    /// dump in the same transaction does not move it.
    function test_patched_accountingPriceIgnoresSpotDump() public {
        _applyPatch();
        uint256 fair = _windowAverage();
        _warmTwap();
        uint256 twap = ICoreVaultPrices(VAULT).getWbnbPerUsd();
        _dumpWbnb(195_000 ether);
        uint256 afterDump = ICoreVaultPrices(VAULT).getWbnbPerUsd();
        emit log_named_decimal_uint("patched: stored window avg (market)", fair, 18);
        emit log_named_decimal_uint("patched: accounting WBNB per USD (TWAP)", twap, 18);
        emit log_named_decimal_uint("patched: accounting WBNB per USD after dump", afterDump, 18);
        assertApproxEqRel(twap, fair, 0.01e18, "TWAP equals the market rate within 1%");
        assertEq(afterDump, twap, "the dump does not move the accounting price");
    }

    /// Patched: an honest redemption of the same position (no dump) still works and pays
    /// redeemableUsd x TWAP, a few BNB instead of 260.
    function test_patched_honestRedemptionPaysTwapRate() public {
        _applyPatch();
        _warmTwap();
        uint256 attackerBefore = ATTACKER.balance;
        uint256 poolBefore = INSURANCE.balance;

        vm.recordLogs();
        vm.prank(ATTACKER, ATTACKER);
        IPositionHolder(HOLDER).withdraw(VAULT, 0);

        uint256 redeemableUsd;
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bytes32 sig = keccak256("PrincipalRedeemed(address,uint256,uint256)");
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].emitter == VAULT && logs[i].topics[0] == sig) {
                (, redeemableUsd) = abi.decode(logs[i].data, (uint256, uint256));
            }
        }
        uint256 twap = uint256(vm.load(VAULT, bytes32(WBNB_TWAP_SLOT)));
        uint256 paid = ATTACKER.balance - attackerBefore;
        emit log_named_decimal_uint("honest: redeemable USD", redeemableUsd, 18);
        emit log_named_decimal_uint("honest: TWAP WBNB per USD", twap, 18);
        emit log_named_decimal_uint("honest: BNB paid", paid, 18);
        emit log_named_decimal_uint("honest: InsurancePool BNB used", poolBefore - INSURANCE.balance, 18);
        assertGt(redeemableUsd, 0, "position redeemed");
        assertEq(paid, (redeemableUsd * twap) / 1e18, "paid at the TWAP rate");
        assertLt(paid, 10 ether, "a few BNB, not 260");
    }
}
