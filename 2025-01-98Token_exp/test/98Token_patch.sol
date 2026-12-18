// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the 98Token ("98#", Jan 2025) unprotected-swap-wrapper drain.
//
// The fix (patch/fix.diff): Main's PancakeRouter wrappers `swapTokensForTokens` and
// `addLiquidity` become `internal`. The patched runtime in patch/runtime/<address>.hex is the
// patched source (patch/src/Main.sol) compiled with the on-chain contract's exact compiler
// settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same code
// the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run_poc.sh 2025-01-98Token_exp --match-path test/98Token_patch.sol -vv

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

interface IMain {
    function register(address recommendedAddr) external;
    function buyCar(uint256 typeOf) external;
    function getToken() external view returns (uint256);
}

contract NinetyEightTokenPatchTest is Test {
    address constant MAIN = 0xB040D88e61EA79a1289507d56938a6AD9955349C;
    IERC20Min constant USDT = IERC20Min(0x55d398326f99059fF775485246999027B3197955);
    IERC20Min constant TOKEN_98 = IERC20Min(0xc0dDfD66420ccd3a337A17dD5D94eb54ab87523F);
    address constant PAIR = 0xa0ad4B45dc432e950f9e62AAA46995CE40ef4a11;
    address constant ROUTER = 0x10ED43C718714eb63d5aA57B78B54704E256024E;
    address constant BURN = 0x000000000000000000000000000000000000dEaD;
    address constant FIRST_ADDRESS = 0x4913F6884f3a30773f91b978af92e55f44d365C0;
    address constant RECEIVER = 0xf4dc4E9C993A4C0170BEe1Ada5af55063ebD2830;

    string constant PATCHED_RUNTIME = "patch/runtime/0xb040d88e61ea79a1289507d56938a6ad9955349c.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 45462898 - 1);
        vm.label(MAIN, "Main");
        vm.label(PAIR, "USDT/98# pair");
    }

    function _applyPatch() internal {
        vm.etch(MAIN, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The DeFiHackLabs attack from test/98Token_exp.sol: one call to Main's swap wrapper that
    /// sells Main's whole 98# inventory for USDT and sends the USDT to the caller.
    function _attack(address attacker) internal returns (bool ok, bytes memory ret) {
        address[] memory path = new address[](2);
        path[0] = address(TOKEN_98);
        path[1] = address(USDT);
        uint256 amount = TOKEN_98.balanceOf(MAIN);
        vm.prank(attacker);
        (ok, ret) = MAIN.call(
            abi.encodeWithSignature("swapTokensForTokens(address[],uint256,uint256,address)", path, amount, 0, attacker)
        );
    }

    /// Control: on the original code the call drains the pair's USDT to the attacker.
    function test_vulnerable_drainsPairUsdt() public {
        address attacker = makeAddr("attacker");
        uint256 pairUsdtBefore = USDT.balanceOf(PAIR);
        (bool ok,) = _attack(attacker);
        assertTrue(ok, "vulnerable call should succeed");
        emit log_named_decimal_uint("vulnerable: attacker USDT", USDT.balanceOf(attacker), 18);
        emit log_named_decimal_uint("vulnerable: pair USDT before", pairUsdtBefore, 18);
        emit log_named_decimal_uint("vulnerable: pair USDT after", USDT.balanceOf(PAIR), 18);
        assertEq(USDT.balanceOf(attacker), 27995389614557976722846, "attacker gets ~27,995.39 USDT");
        assertEq(TOKEN_98.balanceOf(MAIN), 0, "Main's 98# inventory is gone");
    }

    /// The patched contract: the same call reverts and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        address attacker = makeAddr("attacker");
        uint256 main98Before = TOKEN_98.balanceOf(MAIN);
        uint256 pairUsdtBefore = USDT.balanceOf(PAIR);
        uint256 pair98Before = TOKEN_98.balanceOf(PAIR);

        (bool ok, bytes memory ret) = _attack(attacker);
        assertFalse(ok, "the swap wrapper must not be callable from outside");
        assertEq(ret.length, 0, "no function matches the selector: empty revert data");

        emit log_named_decimal_uint("patched: attacker USDT", USDT.balanceOf(attacker), 18);
        emit log_named_decimal_uint("patched: Main 98# kept", TOKEN_98.balanceOf(MAIN), 18);
        emit log_named_decimal_uint("patched: pair USDT kept", USDT.balanceOf(PAIR), 18);
        assertEq(USDT.balanceOf(attacker), 0, "attacker gets nothing");
        assertEq(TOKEN_98.balanceOf(MAIN), main98Before, "Main keeps its 98# inventory");
        assertEq(USDT.balanceOf(PAIR), pairUsdtBefore, "pair keeps its USDT");
        assertEq(TOKEN_98.balanceOf(PAIR), pair98Before, "pair 98# unchanged");
    }

    /// The sibling wrapper had the same bug (anyone could add Main's tokens as liquidity and take
    /// the LP tokens); it is internal too.
    function test_patched_addLiquidityWrapperNotCallable() public {
        _applyPatch();
        address attacker = makeAddr("attacker");
        uint256 main98Before = TOKEN_98.balanceOf(MAIN);
        vm.prank(attacker);
        (bool ok, bytes memory ret) = MAIN.call(
            abi.encodeWithSignature(
                "addLiquidity(address,address,uint256,uint256,uint256,uint256,address)",
                address(TOKEN_98), address(USDT), main98Before, 0, 0, 0, attacker
            )
        );
        assertFalse(ok, "addLiquidity wrapper must not be callable from outside");
        assertEq(ret.length, 0, "empty revert data");
        assertEq(TOKEN_98.balanceOf(MAIN), main98Before, "Main keeps its 98# inventory");
    }

    /// The patch keeps the game working: an honest player registers and buys a car. buyCar()
    /// pays the 98# reward, swaps half the price into 98# for the burn address through the
    /// now-internal swapTokensForTokens, and forwards the other half to receiverAddress.
    function test_patched_buyCarStillSwapsToBurn() public {
        _loadHonestFlowState();
        _applyPatch();

        address user = makeAddr("honestPlayer"); // an EOA: buyCar is onlyEOA
        deal(address(USDT), user, 100e18);
        uint256 burnBefore = TOKEN_98.balanceOf(BURN);
        uint256 receiverBefore = USDT.balanceOf(RECEIVER);
        uint256 pairUsdtBefore = USDT.balanceOf(PAIR);
        uint256 expectedReward = 100e18 * 1e18 / IMain(MAIN).getToken();

        vm.startPrank(user, user);
        USDT.approve(MAIN, type(uint256).max);
        IMain(MAIN).register(FIRST_ADDRESS);
        IMain(MAIN).buyCar(1); // car type 1 = 100 USDT
        vm.stopPrank();

        emit log_named_decimal_uint("patched buyCar: player 98# reward", TOKEN_98.balanceOf(user), 18);
        emit log_named_decimal_uint("patched buyCar: 98# bought for burnAddr", TOKEN_98.balanceOf(BURN) - burnBefore, 18);
        emit log_named_decimal_uint("patched buyCar: USDT to receiver", USDT.balanceOf(RECEIVER) - receiverBefore, 18);
        assertEq(USDT.balanceOf(user), 0, "player paid 100 USDT");
        assertEq(TOKEN_98.balanceOf(user), expectedReward, "player gets the priced 98# reward");
        assertGt(TOKEN_98.balanceOf(BURN), burnBefore, "internal swap bought 98# for burnAddr");
        assertEq(USDT.balanceOf(PAIR), pairUsdtBefore + 50e18, "50 USDT went into the pair via the swap");
        assertEq(USDT.balanceOf(RECEIVER), receiverBefore + 50e18, "the other 50 USDT went to receiverAddress");
        assertEq(USDT.balanceOf(MAIN), 0, "Main keeps no USDT");
    }

    /// anvil_state.json only holds the storage the exploit touched. buyCar() also reads these
    /// slots; the values are the real ones at block 45,462,897 (read with `cast storage` from a
    /// BSC archive node). Slots that are zero on chain need no write.
    function _loadHonestFlowState() internal {
        // Main (Ownable._owner is slot 0; Main's own variables start at slot 1)
        vm.store(MAIN, bytes32(uint256(1)), bytes32(uint256(uint160(address(TOKEN_98))))); // Token
        vm.store(MAIN, bytes32(uint256(2)), bytes32(uint256(uint160(RECEIVER)))); // receiverAddress
        vm.store(MAIN, bytes32(uint256(3)), bytes32(uint256(uint160(FIRST_ADDRESS)))); // firstAddress
        vm.store(MAIN, keccak256(abi.encode(FIRST_ADDRESS, uint256(5))), bytes32(uint256(1))); // directThrust[first].length
        vm.store(MAIN, keccak256(abi.encode(FIRST_ADDRESS, uint256(6))), bytes32(uint256(1))); // allowRecommend[first]
        vm.store(MAIN, bytes32(uint256(7)), bytes32(uint256(100e18))); // carPrices[0]
        // USDT (BEP20USDT: _balances slot 1, _allowances slot 2)
        vm.store(
            address(USDT),
            keccak256(abi.encode(ROUTER, keccak256(abi.encode(MAIN, uint256(2))))),
            bytes32(uint256(0xffffffffffffffffffffffffffffffffffffffffffffffefbca9e577d6cfffff))
        ); // allowance[Main][router] (constructor max approval, partly used)
        vm.store(address(USDT), keccak256(abi.encode(RECEIVER, uint256(1))), bytes32(uint256(0x1043760ae3a5b7e000))); // balance[receiver]
        // 98# (ERC20 _balances slot 0, transferNotRestrict slot 8)
        vm.store(address(TOKEN_98), keccak256(abi.encode(BURN, uint256(0))), bytes32(uint256(0x211fa203fddb64bbb9ef57d))); // balance[burnAddr]
        vm.store(address(TOKEN_98), keccak256(abi.encode(PAIR, uint256(8))), bytes32(uint256(1))); // transferNotRestrict[pair]
    }
}
