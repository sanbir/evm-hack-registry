// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {Money} from "./BBT_exp.sol";

// Patch verification for the BBT (BloomBeans) infinite mint, March 2024.
//
// The fix (patch/fix.diff): BBToken.setRegistry() requires msg.sender to be the BloomBeans
// admin 0xb0Ab…5a38, the same check setMaxSupply() already uses. The patched runtime in
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain contract's exact compiler settings; it is built by crypto-training's
// scripts/build-poc-patch.mjs and is the same code the EVM Playground runs in "Patched"
// mode. It is etched over the implementation the BBT proxy delegatecalls into.
//
// Run offline: _shared/run_poc.sh 2024-03-BBT_exp --match-path test/BBT_patch.sol -vv

interface IBBToken {
    function registry() external view returns (address);
    function setRegistry(address _registry) external;
    function mint(address _user, uint256 _amount) external;
    function totalSupply() external view returns (uint256);
    function balanceOf(address) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IERC20Bal {
    function balanceOf(address) external view returns (uint256);
}

/// Minimal stand-in for BloomBeans' Registry (contracts/utils/Registry.sol): name -> module.
contract TestRegistry {
    mapping(string => address) public registry;

    function setContractAddress(string memory _name, address _address) external {
        registry[_name] = _address;
    }

    function getContractAddress(string memory _name) external view returns (address) {
        return registry[_name];
    }
}

contract BBTPatchTest is Test {
    IBBToken constant BBT = IBBToken(0x3541499cda8CA51B24724Bb8e7Ce569727406E04); // proxy
    address constant BBT_IMPL = 0x74463eD91bfA45bCa06d59e8B383A89709842F69;
    address constant ADMIN = 0xb0Ab5d6F8e99C07Fa4965524bbe9C57D9eD35a38; // setMaxSupply()'s admin
    address constant REAL_REGISTRY = 0xBbf4BF38A93B04a0AD4dC37952B155f8e6DB7508;
    IERC20Bal constant WETH = IERC20Bal(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    IERC20Bal constant USDC = IERC20Bal(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    address constant BBT_WETH_PAIR = 0xDEC556c2DDF5D79f56801e8A669a1eEba23af94d;
    address constant BLM_USDC_PAIR = 0x454bd6d9cB1a33dD74AD07048659cF280dd315A4;
    address constant USDC_WETH_PAIR = 0xB4e16d0168e52d35CaCD2c6185b44281Ec28C9Dc;

    string constant PATCHED_RUNTIME = "patch/runtime/0x74463ed91bfa45bca06d59e8b383a89709842f69.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 19_417_822);
        vm.label(address(BBT), "BBToken proxy");
        vm.label(BBT_IMPL, "BBToken impl");
    }

    function _applyPatch() internal {
        vm.etch(BBT_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Control: on the original code the PoC's own attack contract mints 1e37 BBT and
    /// drains the pools (same exploit, same fork block).
    function test_vulnerable_infiniteMintDrainsPools() public {
        uint256 supplyBefore = BBT.totalSupply();
        uint256 pairWethBefore = WETH.balanceOf(BBT_WETH_PAIR);
        uint256 usdcWethBefore = WETH.balanceOf(USDC_WETH_PAIR);

        Money money = new Money(); // the constructor runs setRegistry -> mint -> two swaps

        emit log_named_decimal_uint("vulnerable: attacker ETH", address(money).balance, 18);
        emit log_named_decimal_uint("vulnerable: BBT/WETH pair lost WETH", pairWethBefore - WETH.balanceOf(BBT_WETH_PAIR), 18);
        emit log_named_decimal_uint("vulnerable: USDC/WETH pair lost WETH", usdcWethBefore - WETH.balanceOf(USDC_WETH_PAIR), 18);
        assertEq(address(money).balance, 5_063_858_067_635_448_251, "attacker nets 5.0639 ETH");
        assertTrue(BBT.registry() != REAL_REGISTRY, "registry hijacked");
        assertEq(BBT.totalSupply(), supplyBefore + 1e37, "1e37 BBT minted for free");
    }

    /// The patched token: the same attack reverts at setRegistry() and nothing changes.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 supplyBefore = BBT.totalSupply();
        uint256 pairWethBefore = WETH.balanceOf(BBT_WETH_PAIR);
        uint256 usdcWethBefore = WETH.balanceOf(USDC_WETH_PAIR);
        uint256 blmUsdcBefore = USDC.balanceOf(BLM_USDC_PAIR);

        vm.expectRevert(bytes("Not authorized"));
        new Money();

        emit log_named_address("patched: registry after attack", BBT.registry());
        emit log_named_decimal_uint("patched: BBT/WETH pair WETH", WETH.balanceOf(BBT_WETH_PAIR), 18);
        assertEq(BBT.registry(), REAL_REGISTRY, "registry unchanged");
        assertEq(BBT.totalSupply(), supplyBefore, "no BBT minted");
        assertEq(WETH.balanceOf(BBT_WETH_PAIR), pairWethBefore, "BBT/WETH pair keeps its WETH");
        assertEq(WETH.balanceOf(USDC_WETH_PAIR), usdcWethBefore, "USDC/WETH pair keeps its WETH");
        assertEq(USDC.balanceOf(BLM_USDC_PAIR), blmUsdcBefore, "BLM/USDC pair keeps its USDC");
    }

    /// The patched token still works: the admin can repoint the registry, a registered
    /// module mints, an unregistered caller cannot, and outsiders cannot touch the registry.
    function test_patched_adminSetsRegistryAndModulesMint() public {
        _applyPatch();
        address savings = makeAddr("savingsModule");
        address alice = makeAddr("alice");
        address bob = makeAddr("bob");
        TestRegistry reg = new TestRegistry();
        reg.setContractAddress("Savings", savings);

        vm.prank(bob);
        vm.expectRevert(bytes("Not authorized"));
        BBT.setRegistry(address(reg));

        vm.prank(ADMIN);
        BBT.setRegistry(address(reg));
        assertEq(BBT.registry(), address(reg), "admin can set the registry");

        uint256 supplyBefore = BBT.totalSupply();
        vm.prank(savings);
        BBT.mint(alice, 100 ether);
        assertEq(BBT.balanceOf(alice), 100 ether, "registered module mints");
        assertEq(BBT.totalSupply(), supplyBefore + 100 ether);

        vm.prank(bob);
        vm.expectRevert(bytes("BBToken: Not Registered"));
        BBT.mint(bob, 1 ether);

        vm.prank(alice);
        BBT.transfer(bob, 40 ether);
        assertEq(BBT.balanceOf(bob), 40 ether, "transfers unaffected");

        vm.prank(ADMIN);
        BBT.setRegistry(REAL_REGISTRY);
        assertEq(BBT.registry(), REAL_REGISTRY, "admin can restore the registry");
    }
}
