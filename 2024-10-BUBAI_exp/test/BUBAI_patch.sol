// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {AttackerC} from "./2024-10-BUBAI.sol";

// Patch verification for the ORAAI (BUBAI) drain, Oct 2024.
//
// The fix (patch/fix.diff): stuckToken(_stuck) requires _stuck == address(this), so the
// allowance it writes for the hard-coded _oracex address can only cover tokens stuck in the
// ORAAI contract itself, never the Uniswap pair's (or any holder's) balance. The patched
// runtime in patch/runtime/<address>.hex is the patched source compiled with the on-chain
// contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched" mode.
//
// Replay model (same as the Playground's patched run): the original PoC never calls
// stuckToken(); it pranks the pair into approving the attack contract. Here the real grant
// runs instead. On mainnet _oracex is the attacker's own contract, so the attack contract is
// written into ORAAI's _oracex slot (slot 6) and then stuckToken(pair) is called by an
// unprivileged address, followed by the unchanged AttackerC.attack().
//
// Run offline: _shared/run_poc.sh 2024-10-BUBAI_exp --match-path test/BUBAI_patch.sol -vv

interface IORAAIFull {
    function stuckToken(address _stuck) external;
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
    function owner() external view returns (address);
    function _maxTxAmount() external view returns (uint256);
}

interface IRouterTrade {
    function swapExactETHForTokensSupportingFeeOnTransferTokens(uint256, address[] calldata, address, uint256)
        external
        payable;
}

contract BUBAIPatchTest is Test {
    IORAAIFull constant TOKEN = IORAAIFull(0xB0f34bA1617BB7C2528e570070b8770E544b003E);
    address constant PAIR = 0x6DABCbd75B29bf19C98a33EcAC2eF7d6E949D75D;
    address constant ROUTER = 0x7a250d5630B4cF539739dF2C5dAcb4c659F2488D;
    address constant WETH_ = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    address constant ATTACKER = 0xa60fae100d9c3d015c9CD7107F95cBacF58A1CbD;
    address constant ORACEX = 0xD15Ef15ec38a0DC4DA8948Ae51051cC40A41959b;
    bytes32 constant ORACEX_SLOT = bytes32(uint256(6));
    string constant PATCHED_RUNTIME = "patch/runtime/0xb0f34ba1617bb7c2528e570070b8770e544b003e.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 21074245);
        vm.label(address(TOKEN), "ORAAI");
        vm.label(PAIR, "ORAAI/WETH pair");
    }

    function _applyPatch() internal {
        vm.etch(address(TOKEN), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The sparse fork dump never captured ORAAI's _oracex slot (the PoC never reads it), so it
    /// reads as 0. Restore its real on-chain value: the source's constant initializer
    /// 0xD15E...959b, also returned by eth_getStorageAt(ORAAI, 6); no setter exists.
    function _restoreOracex() internal {
        vm.store(address(TOKEN), ORACEX_SLOT, bytes32(uint256(uint160(ORACEX))));
    }

    /// Deploy AttackerC exactly as the PoC does and let it play _oracex (the attacker's contract
    /// on mainnet). The pair's allowance to _oracex starts at 0 in the fork state.
    /// CREATE2 with a fixed salt: a plain CREATE from the test hits CreateCollision in this
    /// fork state (the PoC's own testPoC() fails that way, see the write-up's Fix section).
    function _deployAsOracex() internal returns (AttackerC attC) {
        vm.prank(ATTACKER, ATTACKER);
        attC = new AttackerC{salt: bytes32(uint256(0xB0BA1))}();
        vm.store(address(TOKEN), ORACEX_SLOT, bytes32(uint256(uint160(address(attC)))));
        assertEq(TOKEN.allowance(PAIR, address(attC)), 0, "no allowance before the grant");
    }

    function _wethOf(address a) internal view returns (uint256) {
        return IORAAIFull(WETH_).balanceOf(a);
    }

    /// Control: on the original code an unprivileged stuckToken(pair) hands the pair's ORAAI to
    /// _oracex, and the PoC's attack() drains the pool's WETH.
    function test_vulnerable_drainViaStuckToken() public {
        AttackerC attC = _deployAsOracex();
        uint256 attackerBefore = ATTACKER.balance;
        uint256 pairWethBefore = _wethOf(PAIR);

        vm.prank(makeAddr("anyone"));
        TOKEN.stuckToken(PAIR);
        assertEq(TOKEN.allowance(PAIR, address(attC)), TOKEN._maxTxAmount(), "full-supply allowance over the pair");

        vm.prank(ATTACKER, ATTACKER);
        attC.attack();

        uint256 profit = ATTACKER.balance - attackerBefore;
        emit log_named_decimal_uint("vulnerable: pair WETH before", pairWethBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair WETH after", _wethOf(PAIR), 18);
        emit log_named_decimal_uint("vulnerable: attacker profit (ETH)", profit, 18);
        assertGt(profit, 45.9 ether, "pool WETH drained to the attacker");
        assertLt(_wethOf(PAIR), 1e15, "pair left with dust WETH");
    }

    /// The same attack against the patched token: the grant reverts, the drain reverts, the pool is intact.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        AttackerC attC = _deployAsOracex();
        uint256 attackerBefore = ATTACKER.balance;
        uint256 pairWethBefore = _wethOf(PAIR);
        uint256 pairTokBefore = TOKEN.balanceOf(PAIR);

        vm.prank(makeAddr("anyone"));
        vm.expectRevert(bytes("stuckToken: only the token's own balance"));
        TOKEN.stuckToken(PAIR);
        assertEq(TOKEN.allowance(PAIR, address(attC)), 0, "no allowance over the pair");

        vm.prank(ATTACKER, ATTACKER);
        vm.expectRevert(bytes("ERC20: transfer amount exceeds allowance"));
        attC.attack();

        emit log_named_decimal_uint("patched: pair ORAAI", TOKEN.balanceOf(PAIR), 9);
        emit log_named_decimal_uint("patched: pair WETH", _wethOf(PAIR), 18);
        assertEq(TOKEN.balanceOf(PAIR), pairTokBefore, "pair keeps its ORAAI");
        assertEq(_wethOf(PAIR), pairWethBefore, "pair keeps its WETH");
        assertEq(ATTACKER.balance, attackerBefore, "attacker gains nothing");
        // Not even the owner slot could help: ownership was renounced before the attack.
        assertEq(TOKEN.owner(), address(0));
    }

    /// The rescue function still works for its legitimate purpose: ORAAI stuck in the token
    /// contract itself can be pulled by the (real) _oracex tax wallet.
    function test_patched_stuckTokenRescuesOwnBalance() public {
        _applyPatch();
        _restoreOracex();
        uint256 stuck = TOKEN.balanceOf(address(TOKEN));
        assertGt(stuck, 0, "the token contract holds tax ORAAI");

        vm.prank(makeAddr("anyone"));
        TOKEN.stuckToken(address(TOKEN));
        assertEq(TOKEN.allowance(address(TOKEN), ORACEX), TOKEN._maxTxAmount(), "rescue allowance granted");

        uint256 oracexBefore = TOKEN.balanceOf(ORACEX);
        vm.prank(ORACEX);
        TOKEN.transferFrom(address(TOKEN), ORACEX, stuck / 2);
        assertGt(TOKEN.balanceOf(ORACEX), oracexBefore, "tax wallet received the stuck ORAAI");
        assertEq(TOKEN.allowance(address(TOKEN), ORACEX), TOKEN._maxTxAmount() - stuck / 2, "allowance consumed");
    }

    /// Ordinary ERC20 use and buying from the pool are unchanged. (Sells are not exercised: every
    /// sell pushes ETH to the tax wallet _oracex, whose unverified fallback reverts for an
    /// ordinary seller in this fork state; that contract and that path are untouched by the patch.)
    function test_patched_transfersApprovalsAndBuysStillWork() public {
        _applyPatch();
        _restoreOracex();
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        deal(address(TOKEN), alice, 1_000_000e9);

        vm.prank(alice);
        TOKEN.approve(bob, 100_000e9);
        vm.prank(bob);
        TOKEN.transferFrom(alice, bob, 100_000e9);
        assertEq(TOKEN.allowance(alice, bob), 0, "allowance spent");
        assertEq(TOKEN.balanceOf(bob), 99_000e9, "bob receives the amount minus the 1% tax");

        // Buying from the pool still works (a buy does not touch stuckToken or _oracex).
        address[] memory path = new address[](2);
        path[0] = WETH_;
        path[1] = address(TOKEN);
        address carol = makeAddr("carol");
        vm.deal(carol, 1 ether);
        vm.prank(carol);
        IRouterTrade(ROUTER).swapExactETHForTokensSupportingFeeOnTransferTokens{value: 0.1 ether}(
            0, path, carol, block.timestamp
        );
        emit log_named_decimal_uint("patched: carol bought ORAAI for 0.1 ETH", TOKEN.balanceOf(carol), 9);
        assertGt(TOKEN.balanceOf(carol), 0, "buy works");
    }
}
