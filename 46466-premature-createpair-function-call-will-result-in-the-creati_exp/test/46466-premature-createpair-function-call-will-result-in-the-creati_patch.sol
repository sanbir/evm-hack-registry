// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): UniswapV2Factory.createPair
// only marks a pair as delegated when both tokens already have code, the check Sweep n Flip
// ships in its deployed factory ("SweepnFlip: DELEGATION_RESTRICTED"). Everything else is
// byte-for-byte the vulnerable file, including the Exploit and the attack it runs.
import "../patch/src/test/46466-premature-createpair-function-call-will-result-in-the-creati.sol";

// Patch verification for finding 46466 (premature createPair poisons a future wrapper pair).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/46466-premature-createpair-function-call-will-result-in-the-creati_exp.sol.
//
// Run offline: forge test --offline -vv
contract PrematureCreatePairPatchTest is Test {
    /// Same attack, patched factory: the front-run createPair with the precomputed (code-less)
    /// wrapper address reverts, so no delegated flag is ever written for that pair.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        UniswapV2Factory factory = e.factory();
        address usdc = address(e.usdc());
        address precomputed = factory.computeWrapperAddress(address(e.apes()));

        vm.expectRevert(bytes("DELEGATION_RESTRICTED"));
        e.run();

        // Nothing was poisoned: the pair does not exist and is not delegated in either direction.
        assertFalse(factory.delegates(usdc, precomputed), "pair not delegated");
        assertFalse(factory.delegates(precomputed, usdc), "reverse not delegated");
        assertEq(factory.getPair(usdc, precomputed), address(0), "no pair recorded");
        assertEq(precomputed.code.length, 0, "wrapper not deployed");

        // The honest flow still works afterwards: wrapper first, then a NATIVE pair.
        address wrapper = factory.createWrapper(address(e.apes()));
        assertEq(wrapper, precomputed, "wrapper at the precomputed address");
        factory.createPair(usdc, wrapper);
        assertTrue(factory.isWrapper(wrapper), "wrapper registered");
        assertFalse(factory.delegates(usdc, wrapper), "native pair, not delegated");
        assertFalse(factory.delegates(wrapper, usdc), "native pair, reverse not delegated");
    }

    /// Honest order on the patched factory: createWrapper then createPair gives a native pair.
    function test_patched_wrapperThenPairIsNative() public {
        UniswapV2Factory factory = new UniswapV2Factory();
        MockERC20 usdc = new MockERC20();
        MockERC721 apes = new MockERC721();

        address wrapper = factory.createWrapper(address(apes));
        assertEq(factory.createPair(address(usdc), wrapper), address(factory), "pair created");

        assertTrue(factory.isWrapper(wrapper));
        assertFalse(factory.delegates(address(usdc), wrapper), "native pair must not be delegated");
        assertEq(factory.getPair(wrapper, address(usdc)), address(factory), "pair recorded");
    }

    /// Delegation of two real (deployed) ERC20s still works on the patched factory.
    function test_patched_erc20PairStillDelegated() public {
        UniswapV2Factory factory = new UniswapV2Factory();
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();

        factory.createPair(address(a), address(b));

        assertTrue(factory.delegates(address(a), address(b)), "ERC20 pair delegated");
        assertTrue(factory.delegates(address(b), address(a)), "reverse delegated");
        assertEq(factory.getPair(address(a), address(b)), address(factory), "pair recorded");
    }
}
