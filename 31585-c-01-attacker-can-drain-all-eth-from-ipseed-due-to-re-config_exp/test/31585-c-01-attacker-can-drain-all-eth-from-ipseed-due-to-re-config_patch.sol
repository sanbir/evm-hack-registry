// SPDX-License-Identifier: MIT
pragma solidity 0.8.27;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): IPSeed.spawn requires a
// non-empty projectId, the Pashov recommendation for C-01. Because the stored projectId
// is then never empty, the existing TokenAlreadyExists check stops every second spawn of
// a tokenId. Everything else is byte-for-byte the vulnerable file, including the Exploit
// and the attack it runs.
import "../patch/src/test/31585-c-01-attacker-can-drain-all-eth-from-ipseed-due-to-re-config.sol";

// Patch verification for finding 31585 (IPSeed tokenId re-configuration drains ETH).
// The control (the attack succeeds on the original code) is the PoC's own test,
// test/31585-c-01-attacker-can-drain-all-eth-from-ipseed-due-to-re-config_exp.sol.
//
// Run offline: forge test --offline -vv
contract Finding31585PatchTest is Test {
    /// Same attack, patched IPSeed: the first spawn with an empty projectId reverts, so
    /// nothing is minted for free and the ETH buyers left in IPSeed stays there.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        Token eth = e.eth();
        IPSeed seed = e.seed();
        // IPSeed holds 10 ETH paid in by other buyers.
        eth.mint(address(seed), 10 ether);

        vm.expectRevert(bytes("empty project"));
        e.run();

        uint256 tokenId = seed.computeTokenId(address(e), "");
        assertEq(seed.balanceOf(tokenId, address(e)), 0, "no free mint");
        assertEq(eth.balanceOf(address(seed)), 10 ether, "IPSeed keeps the buyers' 10 ETH");
        assertEq(eth.balanceOf(address(this)), 0, "creator got nothing");
        assertEq(eth.balanceOf(address(e)), 0, "exploit holds nothing");
    }

    /// The same re-configuration with a non-empty projectId: the second spawn now hits
    /// TokenAlreadyExists, so tokens minted at price 0 still sell for 0.
    function test_patched_respawnWithProjectIdReverts() public {
        Token eth = new Token("ETH");
        Curve curve = new Curve();
        IPSeed seed = new IPSeed(eth);
        eth.mint(address(seed), 10 ether);

        uint256 tokenId = seed.computeTokenId(address(this), "proj-1");
        seed.spawn(tokenId, "proj", "PRJ", "proj-1", curve, bytes32(0), address(this));
        seed.mint(tokenId, 10 ether); // price 0 under these parameters

        vm.expectRevert(IPSeed.TokenAlreadyExists.selector);
        seed.spawn(tokenId, "proj", "PRJ", "proj-1", curve, bytes32(uint256(1 ether)), address(this));

        (,,,,,, bytes32 params) = seed.tokenMeta(tokenId);
        assertEq(params, bytes32(0), "curve parameters unchanged");
        seed.sell(tokenId, 10 ether);
        assertEq(eth.balanceOf(address(this)), 0, "sold at the original price 0");
        assertEq(eth.balanceOf(address(seed)), 10 ether, "IPSeed keeps 10 ETH");
    }

    /// Honest flow: spawn with a projectId and a 1 ETH price, buy 2 tokens for 2 ETH,
    /// sell them back for 2 ETH.
    function test_patched_spawnMintSellStillWork() public {
        Token eth = new Token("ETH");
        Curve curve = new Curve();
        IPSeed seed = new IPSeed(eth);
        eth.mint(address(seed), 10 ether);

        uint256 tokenId = seed.computeTokenId(address(this), "proj-1");
        seed.spawn(tokenId, "proj", "PRJ", "proj-1", curve, bytes32(uint256(1 ether)), address(this));
        (,,,, string memory projectId,,) = seed.tokenMeta(tokenId);
        assertEq(projectId, "proj-1", "metadata stored");

        vm.deal(address(this), 2 ether);
        seed.mint{value: 2 ether}(tokenId, 2 ether);
        assertEq(seed.balanceOf(tokenId, address(this)), 2 ether, "bought 2 tokens");

        seed.sell(tokenId, 2 ether);
        assertEq(seed.balanceOf(tokenId, address(this)), 0, "sold all");
        assertEq(eth.balanceOf(address(this)), 2 ether, "paid 2 ETH");
        assertEq(eth.balanceOf(address(seed)), 8 ether, "IPSeed paid out 2 of 10");
    }
}
