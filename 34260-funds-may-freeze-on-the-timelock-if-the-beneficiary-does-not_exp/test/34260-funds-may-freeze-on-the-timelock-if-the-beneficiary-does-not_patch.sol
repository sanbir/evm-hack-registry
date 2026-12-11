// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
import "forge-std/console2.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): DefaultTimeLock.claim no
// longer requires msg.sender == beneficiary, as MixBytes recommends. Anyone may trigger
// the release; the tokens still go to the stored beneficiary. Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the run it performs.
import "../patch/src/test/34260-funds-may-freeze-on-the-timelock-if-the-beneficiary-does-not.sol";

// Patch verification for finding 34260 (dForce DefaultTimeLock.claim beneficiary check).
// The control (the 100 tokens freeze on the original code) is the PoC's own test,
// test/34260-funds-may-freeze-on-the-timelock-if-the-beneficiary-does-not_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding34260PatchTest is Test {
    /// Same run, patched timelock: the third-party claim succeeds, so the exploit's
    /// check that the claim reverted fails and the run is rolled back. Nothing is frozen.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Asset token = e.token();
        address sink = address(e.sink());
        DefaultTimeLock lock = e.timelock();

        vm.expectRevert(bytes("claimed"));
        e.run();

        // The run was rolled back: no agreement, no tokens held by the timelock.
        assertEq(token.balanceOf(address(lock)), 0, "timelock holds nothing");
        assertEq(token.balanceOf(address(e)), 100 ether, "depositor keeps its 100");
        assertEq(token.balanceOf(sink), 0, "sink untouched");

        // The same two calls the exploit makes, outside its assertions: the agreement is
        // created for the sink, the exploit (not the beneficiary) calls claim, and the sink
        // receives the 100 tokens instead of them freezing in the timelock.
        vm.startPrank(address(e));
        uint256 id = lock.execute(sink, 100 ether);
        (bool ok,) = address(lock).call(abi.encodeWithSelector(lock.claim.selector, id));
        vm.stopPrank();
        assertTrue(ok, "third-party claim succeeds");
        assertEq(token.balanceOf(sink), 100 ether, "sink receives 100");
        assertEq(token.balanceOf(address(lock)), 0, "nothing frozen");
        console2.log("sink balance after third-party claim");
        console2.log(token.balanceOf(sink));
    }

    /// The patched claim still pays only the stored beneficiary, only once, and still
    /// works when the beneficiary calls it itself.
    function test_patched_claimPaysStoredBeneficiaryOnce() public {
        Asset token = new Asset();
        ImmutableSink sink = new ImmutableSink();
        DefaultTimeLock lock = new DefaultTimeLock(token);
        address depositor = makeAddr("depositor");
        address alice = makeAddr("alice");
        address stranger = makeAddr("stranger");
        token.mint(depositor, 300 ether);
        vm.startPrank(depositor);
        token.approve(address(lock), type(uint256).max);
        uint256 idSink = lock.execute(address(sink), 100 ether);
        uint256 idAlice = lock.execute(alice, 200 ether);
        vm.stopPrank();
        assertEq(token.balanceOf(address(lock)), 300 ether, "locked");

        // A stranger releases the contract beneficiary's agreement: the tokens go to the
        // sink, never to the caller.
        vm.prank(stranger);
        lock.claim(idSink);
        assertEq(token.balanceOf(address(sink)), 100 ether, "sink paid");
        assertEq(token.balanceOf(stranger), 0, "caller gets nothing");

        // A closed agreement cannot be claimed again.
        vm.prank(stranger);
        vm.expectRevert(bytes("closed"));
        lock.claim(idSink);

        // An EOA beneficiary still claims its own agreement.
        vm.prank(alice);
        lock.claim(idAlice);
        assertEq(token.balanceOf(alice), 200 ether, "alice paid");
        assertEq(token.balanceOf(address(lock)), 0, "timelock empty");
        (address beneficiary, uint256 amount, bool open) = lock.agreements(idAlice);
        assertEq(beneficiary, alice);
        assertEq(amount, 200 ether);
        assertFalse(open, "closed after claim");
    }
}
