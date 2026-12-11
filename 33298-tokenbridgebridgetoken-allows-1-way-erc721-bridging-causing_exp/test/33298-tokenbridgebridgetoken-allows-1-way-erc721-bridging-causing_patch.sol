// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import "forge-std/Test.sol";
// The PATCHED copy of the PoC's contracts (patch/fix.diff): TokenBridge.bridgeToken reads
// the token's decimals() through _safeDecimals, which reverts with DecimalsAreUnknown when
// the call fails instead of falling back to 18, the fix Linea shipped in commit 35c7807.
// Everything else is byte-for-byte the vulnerable file, including the Exploit and its run.
import "../patch/src/test/33298-tokenbridgebridgetoken-allows-1-way-erc721-bridging-causing.sol";

/// A plain ERC20 with metadata, standing in for an honest bridged token.
contract MockERC20 {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint8 public immutable decimals;

    constructor(uint8 d) { decimals = d; }
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

// Patch verification for finding 33298 (Linea TokenBridge accepts an ERC721 one way).
// The control (the NFT locks in the bridge on the original code) is the PoC's own test,
// test/33298-tokenbridgebridgetoken-allows-1-way-erc721-bridging-causing_exp.sol.
//
// Run offline: forge test --offline -vv
contract OneWayNftBridgePatchTest is Test {
    /// Same attack, patched bridge: bridgeToken asks the NFT for decimals(), the call fails,
    /// and the whole bridge call reverts, so the NFT never leaves the user.
    function test_patched_exploitBlocked() public {
        Exploit e = new Exploit();
        MockERC721 nft = e.nft();
        TokenBridge bridge = e.bridge();

        vm.expectRevert(abi.encodeWithSelector(TokenBridge.DecimalsAreUnknown.selector, address(nft)));
        e.run();

        // Nothing is locked and no fungible representation is credited.
        assertEq(nft.ownerOf(5), address(0), "run rolled back: token 5 was never even minted");
        assertEq(bridge.l2Balance(address(nft), address(e)), 0, "no L2 unit");

        // The same NFT, owned and approved by a user, cannot be bridged; the user keeps it.
        nft.mint(address(this), 5);
        nft.approve(address(bridge), 5);
        vm.expectRevert(abi.encodeWithSelector(TokenBridge.DecimalsAreUnknown.selector, address(nft)));
        bridge.bridgeToken(address(nft), 5, address(this));
        assertEq(nft.ownerOf(5), address(this), "user keeps NFT 5");
        assertEq(nft.getApproved(5), address(bridge), "approval untouched");
        assertEq(bridge.l2Balance(address(nft), address(this)), 0, "no L2 unit");
    }

    /// Honest ERC20s with decimals() (18 and 6) still bridge: the tokens move into the
    /// bridge and the recipient is credited on L2.
    function test_patched_erc20StillBridges() public {
        TokenBridge bridge = new TokenBridge();
        address recipient = address(0xBEEF);

        MockERC20 dai = new MockERC20(18);
        dai.mint(address(this), 100e18);
        dai.approve(address(bridge), 100e18);
        bridge.bridgeToken(address(dai), 100e18, recipient);
        assertEq(dai.balanceOf(address(bridge)), 100e18, "DAI locked in bridge");
        assertEq(dai.balanceOf(address(this)), 0, "DAI left the user");
        assertEq(bridge.l2Balance(address(dai), recipient), 1, "recipient credited");

        MockERC20 usdc = new MockERC20(6);
        usdc.mint(address(this), 50e6);
        usdc.approve(address(bridge), 50e6);
        bridge.bridgeToken(address(usdc), 50e6, recipient);
        assertEq(usdc.balanceOf(address(bridge)), 50e6, "USDC locked in bridge");
        assertEq(bridge.l2Balance(address(usdc), recipient), 1, "recipient credited");
    }
}
