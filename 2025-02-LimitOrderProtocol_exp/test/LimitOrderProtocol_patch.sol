// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the OpenOcean Limit Order Protocol (Base, Feb 2025).
//
// The fix (patch/fix.diff): transferTokens() starts with
// `require(msg.sender == address(this), "LOP: only self")`, so only the contract's own
// self-call from swap() can reach it. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain implementation's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched"
// mode. The proxy delegatecalls this implementation, so etching it patches the proxy.
//
// Run offline: _shared/run_poc.sh 2025-02-LimitOrderProtocol_exp -vv

address constant ATTACKER = 0xc2B2197ca4B2eE3b4EB61Fc59E6D592d04a2e26A;
address constant LIMIT_ORDER_PROXY = 0xb5486f71C902fe0844Bb07221Fa8f47834d90B1b;
address constant IMPLEMENTATION = 0xCe8D7Cd4DdB3Fd50bAae0Cc59DBfd786a7f0e44e;
address constant VICTIM = 0xcaF77DeCE27195CEB627feb5b588109b91ae6579;
address constant BRAINS_TOKEN = 0xF25B7DD973e30Dcf219fbED7bD336b9ab5A05DD9;

interface IERC20Min {
    function balanceOf(address) external view returns (uint256);
    function allowance(address, address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
    function transferFrom(address, address, uint256) external returns (bool);
}

interface ILimitOrderProtocol {
    function transferTokens(address token, address from, address to, uint256 amount) external;
    function swap(
        address from,
        address[] calldata path,
        uint256[] calldata amounts,
        address fee,
        bytes calldata swapExtraData,
        bytes32 orderHash
    ) external payable;
    function owner() external view returns (address);
    function updateOperator(address operator, bool on) external;
    function setOOswap(address ooswap) external;
}

/// Minimal ERC-20 for the token a maker receives in the functionality test.
contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

/// Stand-in for OpenOcean's aggregator (getOOswap()): pulls the input token the protocol
/// approved and pays out a fixed amount of the output token.
contract MockAggregator {
    function swap(address src, uint256 amountIn, address dst, uint256 amountOut) external {
        IERC20Min(src).transferFrom(msg.sender, address(this), amountIn);
        IERC20Min(dst).transfer(msg.sender, amountOut);
    }
}

contract LimitOrderProtocolPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0xce8d7cd4ddb3fd50baae0cc59dbfd786a7f0e44e.hex";
    uint256 constant STOLEN = 2_800_000 ether;

    ILimitOrderProtocol constant LOP = ILimitOrderProtocol(LIMIT_ORDER_PROXY);
    IERC20Min constant BRAINS = IERC20Min(BRAINS_TOKEN);

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8548", 26_231_299);
        vm.label(ATTACKER, "Attacker");
        vm.label(LIMIT_ORDER_PROXY, "LimitOrderProtocol Proxy");
        vm.label(IMPLEMENTATION, "LimitOrderProtocol Implementation");
        vm.label(VICTIM, "Victim");
        vm.label(BRAINS_TOKEN, "BRAINS");
    }

    function _applyPatch() internal {
        vm.etch(IMPLEMENTATION, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// The single call from test/LimitOrderProtocol_exp.sol.
    function _attack() internal {
        vm.prank(ATTACKER);
        LOP.transferTokens(BRAINS_TOKEN, VICTIM, ATTACKER, STOLEN);
    }

    /// Control: on the original implementation the attacker drains the victim.
    function test_vulnerable_transferTokensDrainsVictim() public {
        assertEq(BRAINS.balanceOf(VICTIM), STOLEN);
        assertEq(BRAINS.balanceOf(ATTACKER), 0);
        _attack();
        emit log_named_decimal_uint("vulnerable: attacker BRAINS", BRAINS.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("vulnerable: victim BRAINS", BRAINS.balanceOf(VICTIM), 18);
        assertEq(BRAINS.balanceOf(VICTIM), 0, "victim drained");
        assertEq(BRAINS.balanceOf(ATTACKER), STOLEN, "attacker took the full balance");
    }

    /// The patched implementation: the same call reverts and nothing moves.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 victimBefore = BRAINS.balanceOf(VICTIM);
        uint256 allowanceBefore = BRAINS.allowance(VICTIM, LIMIT_ORDER_PROXY);
        assertEq(victimBefore, STOLEN);

        vm.expectRevert(bytes("LOP: only self"));
        _attack();

        emit log_named_decimal_uint("patched: attacker BRAINS", BRAINS.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: victim BRAINS", BRAINS.balanceOf(VICTIM), 18);
        assertEq(BRAINS.balanceOf(VICTIM), victimBefore, "victim keeps every BRAINS");
        assertEq(BRAINS.balanceOf(ATTACKER), 0, "attacker gets nothing");
        assertEq(BRAINS.allowance(VICTIM, LIMIT_ORDER_PROXY), allowanceBefore, "allowance not spent");
    }

    /// The guard is not a role check: even a whitelisted operator cannot use the helper
    /// directly to move a maker's tokens to an arbitrary address.
    function test_patched_operatorCannotCallHelperDirectly() public {
        _applyPatch();
        address operator = makeAddr("operator");
        vm.prank(LOP.owner());
        LOP.updateOperator(operator, true);

        vm.prank(operator);
        vm.expectRevert(bytes("LOP: only self"));
        LOP.transferTokens(BRAINS_TOKEN, VICTIM, operator, 1 ether);
        assertEq(BRAINS.balanceOf(VICTIM), STOLEN);
    }

    /// The patch keeps order filling working: an operator's swap() still pulls the maker's
    /// tokens through the self-call `this.transferTokens(...)`, routes them through the
    /// aggregator, pays the maker and sends the surplus to the owner.
    function test_patched_operatorSwapStillPullsMakerTokens() public {
        _applyPatch();
        address owner = LOP.owner();
        address operator = makeAddr("operator");
        MockToken usdc = new MockToken();
        MockAggregator agg = new MockAggregator();
        usdc.mint(address(agg), 1_000 ether);

        vm.startPrank(owner);
        LOP.updateOperator(operator, true);
        LOP.setOOswap(address(agg));
        vm.stopPrank();

        address[] memory path = new address[](2);
        path[0] = BRAINS_TOKEN;
        path[1] = address(usdc);
        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 1_000 ether; // maker sells 1,000 BRAINS
        amounts[1] = 500 ether; // and must receive at least 500
        bytes memory data = abi.encodeCall(MockAggregator.swap, (BRAINS_TOKEN, 1_000 ether, address(usdc), 600 ether));

        uint256 makerBrainsBefore = BRAINS.balanceOf(VICTIM);
        uint256 ownerUsdcBefore = usdc.balanceOf(owner);

        vm.prank(operator);
        LOP.swap(VICTIM, path, amounts, address(0), data, bytes32(uint256(1)));

        assertEq(makerBrainsBefore - BRAINS.balanceOf(VICTIM), 1_000 ether, "maker's BRAINS pulled");
        assertEq(BRAINS.balanceOf(address(agg)), 1_000 ether, "aggregator received the BRAINS");
        assertEq(usdc.balanceOf(VICTIM), 500 ether, "maker paid the order amount");
        assertEq(usdc.balanceOf(owner) - ownerUsdcBefore, 100 ether, "surplus to the owner");
        assertEq(BRAINS.balanceOf(LIMIT_ORDER_PROXY), 0, "nothing left in the proxy");
    }
}
