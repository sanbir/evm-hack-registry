// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";

// Patch verification for the Swarm Markets XTokenWrapper drain (22 Feb 2024).
//
// The two "XToken" contracts the attack mints on (0xD08E..., 0x0a3f...) were deployed by the
// 25 Jan 2024 attacker and registered in the wrapper through a hijacked Proxy Admin. Swarm
// re-registered the real xTokens afterwards, but registerToken() never clears the old xToken's
// reverse entry, so xTokenToToken[fake] still resolves to DAI / USDC at the fork block.
//
// The fix (patch/fix.diff): unwrap() also requires tokenToXToken[tokenAddress] == _xToken, so
// only the xToken currently registered for an underlying is redeemable. The patched runtime in
// patch/runtime/<address>.hex is the patched source compiled with the on-chain contract's exact
// compiler settings; it is built by crypto-training's scripts/build-poc-patch.mjs and is the same
// code the EVM Playground runs in "Patched" mode.
//
// Run: _shared/run_poc.sh 2024-02-SwarmMarkets_exp --match-path test/SwarmMarkets_patch.sol -vv

interface IERC20Min {
    function balanceOf(address account) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
}

interface IXTokenMin {
    function mint(address account, uint256 amount) external;
    function balanceOf(address account) external view returns (uint256);
}

interface IWrapper {
    function registerToken(address _token, address _xToken) external;
    function wrap(address _token, uint256 _amount) external payable returns (bool);
    function unwrap(address _xToken, uint256 _amount) external returns (bool);
    function tokenToXToken(address) external view returns (address);
    function xTokenToToken(address) external view returns (address);
}

IXTokenMin constant FAKE_XDAI = IXTokenMin(0xD08E245Fdb3f1504aea4056e2C71615DA7001440);
IXTokenMin constant FAKE_XUSDC = IXTokenMin(0x0a3fbF5B4cF80DB51fCAe21efe63f6a36D45d2B2);
IWrapper constant WRAPPER = IWrapper(0x2b9dc65253c035Eb21778cB3898eab5A0AdA0cCe);
IERC20Min constant DAI = IERC20Min(0x6B175474E89094C44Da98b954EedeAC495271d0F);
IERC20Min constant USDC = IERC20Min(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
// Swarm's real xDAI / xUSDC, re-registered by Swarm in block 19,084,788 (RegisterToken events).
address constant REAL_XDAI = 0x6ceb875d9E8D75e0E68040D9BB63b21DE134E843;
address constant REAL_XUSDC = 0x80e32D09fbeaA6aa01D76aA68024670e8dB8A953;

/// Minimal wrapper-only xToken for the functionality test (only the wrapper may mint/burn).
contract TestXToken {
    address public immutable wrapper;
    mapping(address => uint256) public balanceOf;

    constructor(address wrapper_) {
        wrapper = wrapper_;
    }

    function mint(address account, uint256 amount) external {
        require(msg.sender == wrapper, "must have wrapper role");
        balanceOf[account] += amount;
    }

    function burnFrom(address account, uint256 amount) external {
        require(msg.sender == wrapper, "must have wrapper role");
        balanceOf[account] -= amount;
    }
}

/// The DeFiHackLabs attack from test/SwarmMarkets_exp.sol, moved into its own contract so it
/// can run against both versions.
contract SwarmMarketsAttacker {
    function run() external {
        uint256 daiFloat = DAI.balanceOf(address(WRAPPER));
        uint256 usdcFloat = USDC.balanceOf(address(WRAPPER));
        FAKE_XDAI.mint(address(this), daiFloat);
        FAKE_XUSDC.mint(address(this), usdcFloat);
        WRAPPER.unwrap(address(FAKE_XDAI), daiFloat);
        WRAPPER.unwrap(address(FAKE_XUSDC), usdcFloat);
    }
}

contract SwarmMarketsPatchTest is Test {
    string constant PATCHED_RUNTIME = "patch/runtime/0x2b9dc65253c035eb21778cb3898eab5a0ada0cce.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 19_286_457 - 1);
        vm.label(address(FAKE_XDAI), "fake xDAI");
        vm.label(address(FAKE_XUSDC), "fake xUSDC");
        vm.label(address(WRAPPER), "XTokenWrapper");
        vm.label(address(DAI), "DAI");
        vm.label(address(USDC), "USDC");
        // anvil_state.json is a sparse snapshot holding only the slots the original attack
        // touched. Fill in the two forward registrations the patched check reads, with their
        // mainnet values at this block (set in block 19,084,788, unchanged until 19,296,325).
        vm.store(address(WRAPPER), keccak256(abi.encode(address(DAI), uint256(2))), bytes32(uint256(uint160(REAL_XDAI))));
        vm.store(address(WRAPPER), keccak256(abi.encode(address(USDC), uint256(2))), bytes32(uint256(uint160(REAL_XUSDC))));
    }

    /// Gives `account` REGISTRY_MANAGER_ROLE (AccessControl._roles at slot 0, members._indexes at +1).
    function _grantRegistryManager(address account) internal {
        bytes32 roleData = keccak256(abi.encode(keccak256("REGISTRY_MANAGER_ROLE"), uint256(0)));
        bytes32 indexSlot = keccak256(abi.encode(bytes32(uint256(uint160(account))), uint256(roleData) + 1));
        vm.store(address(WRAPPER), indexSlot, bytes32(uint256(1)));
    }

    function _applyPatch() internal {
        vm.etch(address(WRAPPER), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: the unpatched wrapper pays out its whole DAI and USDC float for fake xTokens.
    function test_vulnerable_wrapperDrained() public {
        uint256 daiBefore = DAI.balanceOf(address(WRAPPER));
        uint256 usdcBefore = USDC.balanceOf(address(WRAPPER));
        SwarmMarketsAttacker attacker = new SwarmMarketsAttacker();
        attacker.run();
        emit log_named_decimal_uint("vulnerable: attacker DAI", DAI.balanceOf(address(attacker)), 18);
        emit log_named_decimal_uint("vulnerable: attacker USDC", USDC.balanceOf(address(attacker)), 6);
        assertEq(DAI.balanceOf(address(attacker)), daiBefore, "attacker took the wrapper's DAI");
        assertEq(USDC.balanceOf(address(attacker)), usdcBefore, "attacker took the wrapper's USDC");
        assertEq(DAI.balanceOf(address(WRAPPER)), 0, "wrapper DAI drained");
        assertEq(USDC.balanceOf(address(WRAPPER)), 0, "wrapper USDC drained");
    }

    /// The patched wrapper: the same attack reverts on the first unwrap and nothing leaves it.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        // The stale state the attack relies on is still there.
        assertEq(WRAPPER.xTokenToToken(address(FAKE_XDAI)), address(DAI));
        assertEq(WRAPPER.tokenToXToken(address(DAI)), REAL_XDAI);

        uint256 daiBefore = DAI.balanceOf(address(WRAPPER));
        uint256 usdcBefore = USDC.balanceOf(address(WRAPPER));
        SwarmMarketsAttacker attacker = new SwarmMarketsAttacker();
        vm.expectRevert(bytes("xToken is not registered"));
        attacker.run();

        emit log_named_decimal_uint("patched: wrapper DAI", DAI.balanceOf(address(WRAPPER)), 18);
        emit log_named_decimal_uint("patched: wrapper USDC", USDC.balanceOf(address(WRAPPER)), 6);
        assertEq(DAI.balanceOf(address(WRAPPER)), daiBefore, "wrapper keeps its DAI");
        assertEq(USDC.balanceOf(address(WRAPPER)), usdcBefore, "wrapper keeps its USDC");
        assertEq(DAI.balanceOf(address(attacker)), 0, "attacker gets no DAI");
        assertEq(USDC.balanceOf(address(attacker)), 0, "attacker gets no USDC");
    }

    /// Each fake xToken is rejected on its own, not only as part of the full attack.
    function test_patched_staleXTokensRejected() public {
        _applyPatch();
        FAKE_XUSDC.mint(address(this), 1e6);
        vm.expectRevert(bytes("xToken is not registered"));
        WRAPPER.unwrap(address(FAKE_XUSDC), 1e6);
    }

    /// The patch keeps the wrapper working: a registered xToken wraps and unwraps 1:1; after the
    /// underlying is re-registered to a new xToken, only the new one is redeemable.
    function test_patched_wrapUnwrapAndReRegistration() public {
        _applyPatch();
        address manager = makeAddr("registryManager");
        address user = makeAddr("user");
        _grantRegistryManager(manager);
        TestXToken xA = new TestXToken(address(WRAPPER));
        TestXToken xB = new TestXToken(address(WRAPPER));

        vm.prank(manager);
        WRAPPER.registerToken(address(DAI), address(xA));

        uint256 amount = 100 ether;
        deal(address(DAI), user, amount);
        uint256 wrapperBefore = DAI.balanceOf(address(WRAPPER));

        vm.startPrank(user);
        DAI.approve(address(WRAPPER), amount);
        WRAPPER.wrap(address(DAI), amount);
        assertEq(xA.balanceOf(user), amount, "user got xA");
        assertEq(DAI.balanceOf(address(WRAPPER)), wrapperBefore + amount, "wrapper holds the DAI");
        WRAPPER.unwrap(address(xA), amount / 2);
        vm.stopPrank();
        assertEq(DAI.balanceOf(user), amount / 2, "half unwrapped 1:1");

        // Re-register DAI to xB: xA keeps its reverse entry, exactly like the fake xDAI did.
        vm.prank(manager);
        WRAPPER.registerToken(address(DAI), address(xB));
        assertEq(WRAPPER.xTokenToToken(address(xA)), address(DAI), "stale reverse entry remains");

        vm.prank(user);
        vm.expectRevert(bytes("xToken is not registered"));
        WRAPPER.unwrap(address(xA), amount / 2);

        vm.startPrank(user);
        DAI.approve(address(WRAPPER), amount / 2);
        WRAPPER.wrap(address(DAI), amount / 2);
        WRAPPER.unwrap(address(xB), amount / 2);
        vm.stopPrank();
        assertEq(xB.balanceOf(user), 0, "xB burned");
        assertEq(DAI.balanceOf(user), amount / 2, "user got the DAI back from xB");
        assertEq(DAI.balanceOf(address(WRAPPER)), wrapperBefore + amount / 2, "only xA's unredeemed half stays");
    }
}
