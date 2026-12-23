// SPDX-License-Identifier: UNLICENSED
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): getTermsInfo takes
// _tokenIndex and reads one 116-byte record, the fix MetaMask shipped in
// delegation-framework commit 49b57f4. The patched Exploit makes the same four
// calls (price both lists, then redeem both under the same gas cap) through the
// indexed API: index 0 for the one-record list, index 199 for the long list.
import "../patch/src/test/56801-gettermsinfo-reverts-because-of-block-gas-limit-fixed-consen.sol";

// Patch verification for finding 56801 (getTermsInfo scans every terms record).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/56801-gettermsinfo-reverts-because-of-block-gas-limit-fixed-consen_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding56801PatchTest is Test {
    address internal constant RECEIVER = 0x3333333333333333333333333333333333333333;

    /// Same run, patched enforcer: the late token is read at index 199 in one
    /// lookup, so the gas-capped late redeem succeeds and nothing stays locked.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        e.run();

        assertEq(e.decodedLast(), 1_000 ether, "index 199 still decodes 1000");
        assertEq(e.earlyOk(), 1, "index 0 redeems inside the cap");
        assertEq(e.lateOk(), 1, "index 199 redeems inside the same cap");
        assertEq(e.lockedLeft(), 0, "no DGT left locked in the enforcer");
        assertEq(Mini(address(e.token())).balanceOf(RECEIVER), 1_100 ether, "both 100 and 1000 moved");
        emit log_named_uint("gasFirst", e.gasFirst());
        emit log_named_uint("gasLast", e.gasLast());
        emit log_named_uint("cap", e.cap());
    }

    /// An honest caller redeems by index. Two lists of 200 records hold the
    /// delegated token at record 1 and at record 200. The least gas the enforcer
    /// needs for redeem is the same for index 0 and index 199, and below the
    /// Exploit's cap, so the cost no longer depends on where the token sits.
    function test_patched_indexedRedeemStillWorks() public {
        Mini token = new Mini();
        MultiTokenPeriodEnforcer enforcer = new MultiTokenPeriodEnforcer(token);
        token.mint(address(enforcer), 1_001 ether);

        uint256 n = 200;
        bytes memory termsLast = _terms(n, n - 1, address(token), 1_000 ether);
        bytes memory termsFirst = _terms(n, 0, address(token), 1 ether);

        (address token_, uint256 periodAmount_, uint256 periodDuration_, uint256 startDate_) =
            enforcer.getTermsInfo(termsLast, n - 1);
        assertEq(token_, address(token), "index 199 is the delegated token");
        assertEq(periodAmount_, 1_000 ether, "periodAmount at index 199");
        assertEq(periodDuration_, 86400, "periodDuration at index 199");
        assertEq(startDate_, 1, "startDate at index 199");

        bytes memory callLast =
            abi.encodeWithSelector(enforcer.redeem.selector, termsLast, address(token), RECEIVER, n - 1);
        bytes memory callFirst =
            abi.encodeWithSelector(enforcer.redeem.selector, termsFirst, address(token), RECEIVER, 0);
        uint256 minFirst = _minGas(address(enforcer), callFirst);
        uint256 minLast = _minGas(address(enforcer), callLast);
        emit log_named_uint("minGasIndex0", minFirst);
        emit log_named_uint("minGasIndex199", minLast);
        assertEq(minLast, minFirst, "index 199 needs the same gas as index 0");
        assertLt(minLast, 48_339, "fits under the Exploit's cap");

        (bool ok,) = address(enforcer).call{gas: minLast}(callLast);
        assertTrue(ok, "index 199 redeems with exactly that gas");
        assertEq(token.balanceOf(RECEIVER), 1_000 ether, "indexed redeem moved 1000");
        assertEq(token.balanceOf(address(enforcer)), 1 ether, "only the index-0 list's 1 DGT is left");

        vm.expectRevert(bytes("MultiTokenPeriodEnforcer:invalid-token-index"));
        enforcer.getTermsInfo(termsLast, n);

        vm.expectRevert(bytes("MultiTokenPeriodEnforcer:token-mismatch"));
        enforcer.redeem(termsLast, address(token), RECEIVER, 0);
    }

    /// n records of 116 bytes; record `at` is (who, amount), the rest are filler.
    function _terms(uint256 n, uint256 at, address who_, uint256 amount_) internal pure returns (bytes memory terms) {
        terms = new bytes(n * 116);
        for (uint256 i; i < n; ++i) {
            address who = i == at ? who_ : address(uint160(0xA000 + i));
            uint256 amount = i == at ? amount_ : uint256(1 ether);
            uint256 off = i * 116;
            assembly {
                let p := add(add(terms, 32), off)
                mstore(p, shl(96, who))
                mstore(add(p, 20), amount)
                mstore(add(p, 52), 86400)
                mstore(add(p, 84), 1)
            }
        }
    }

    /// Least gas for which `data` succeeds on `target`; each probe runs on the same state.
    function _minGas(address target, bytes memory data) internal returns (uint256) {
        uint256 lo = 0;
        uint256 hi = 200_000;
        while (lo < hi) {
            uint256 mid = (lo + hi) / 2;
            uint256 snap = vm.snapshotState();
            (bool ok,) = target.call{gas: mid}(data);
            vm.revertToState(snap);
            if (ok) hi = mid;
            else lo = mid + 1;
        }
        return lo;
    }
}
