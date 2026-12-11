// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): setMinimumDistribution is
// renamed to setMinimumDistribution_ and made internal, the fix Basis shipped for
// TOB-Basis-020. The Exploit sends the same calldata as before (it reaches the old
// selector through IMultiDistributorV1, because the patched contract no longer has it).
import "../patch/src/test/16760-setminimumdistribution-not-protected.sol";

/// A trusted distributor built on the patched base: only its owner can register a
/// distribution, through the now-internal setMinimumDistribution_.
contract TrustedDistributor is MultiDistributor {
    address public immutable owner;

    constructor() {
        owner = msg.sender;
    }

    function addDistribution(address token, uint256 tokenMinDistribution) external {
        require(msg.sender == owner, "not owner");
        setMinimumDistribution_(token, tokenMinDistribution);
    }
}

// Patch verification for finding 16760 (setMinimumDistribution is not protected).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/16760-setminimumdistribution-not-protected_exp.sol.
//
// Run offline: forge test --offline -vv
contract SetMinimumDistributionPatchTest is Test {
    /// Same attack, patched distributor: the first setMinimumDistribution call hits no
    /// function and reverts, so the token list never grows and distribute() never runs.
    function test_patched_exploitBlocked() public {
        Exploit exploit = new Exploit();
        MultiDistributor distributor = exploit.distributor();
        assertEq(distributor.tokenCount(), 1, "setup: one registered token");

        vm.expectRevert(bytes(""));
        exploit.run();

        assertEq(distributor.tokenCount(), 1, "token list not grown");
        assertEq(distributor.distributionIterations(), 0, "no inflated distribution");
        assertEq(exploit.inserted(), 0, "attacker recorded nothing");
        assertEq(exploit.iterations(), 0, "attacker recorded nothing");
    }

    /// An untrusted caller cannot reach the setter directly either.
    function test_patched_untrustedCallerCannotRegister() public {
        MultiDistributor distributor = new MultiDistributor();
        vm.prank(address(0xB0B));
        (bool ok,) = address(distributor).call(
            abi.encodeWithSignature("setMinimumDistribution(address,uint256)", address(0x1234), uint256(0))
        );
        assertFalse(ok, "old public setter is gone");
        assertEq(distributor.tokenCount(), 1, "token list unchanged");
    }

    /// Trusted code built on the patched contract still registers and updates
    /// distributions, and distribute() iterates exactly the registered tokens.
    function test_patched_trustedRegistrationAndDistributeWork() public {
        TrustedDistributor distributor = new TrustedDistributor();
        address token = address(0xA11CE);

        distributor.addDistribution(token, 5);
        assertEq(distributor.tokenCount(), 2, "token registered");
        assertEq(distributor.tokens(1), token, "appended at the end");
        assertEq(distributor.minDistribution(token), 5, "minimum set");

        distributor.addDistribution(token, 7);
        assertEq(distributor.tokenCount(), 2, "re-setting does not append again");
        assertEq(distributor.minDistribution(token), 7, "minimum updated");

        vm.prank(address(0xB0B));
        vm.expectRevert(bytes("not owner"));
        distributor.addDistribution(address(0xBAD), 0);
        assertEq(distributor.tokenCount(), 2, "untrusted caller blocked");

        distributor.distribute();
        assertEq(distributor.distributionIterations(), 2, "distribute loops the registered tokens");
    }
}
