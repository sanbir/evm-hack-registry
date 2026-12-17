// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
import {OpenLeverageDrain} from "./2023-10-OpenLeverage.sol";

// Patch verification for the OpenLeverage RewardVaultDelegator takeover (BSC, Oct 2023).
//
// The fix (patch/fix.diff): RewardVault.initialize() gets the contract's own `onlyAdmin`
// modifier. RewardVaultDelegator's constructor sets `admin = msg.sender` before it
// delegatecalls initialize(), so the deployment call still passes; afterwards nobody but
// the admin can reach initialize() through the proxy's fallback.
//
// The patched runtime in patch/runtime/<address>.hex is patch/src/contracts/RewardVault.sol
// compiled with the on-chain implementation's exact compiler settings; it is built by
// crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM Playground runs
// in "Patched" mode. It is etched over the implementation 0x3D11…36F8 that the proxy
// delegatecalls into.
//
// The attack is the Playground's exploit contract (test/2023-10-OpenLeverage.sol), a
// verbatim copy of the inline attack in test/OpenLeverage_exp.sol.
//
// Run offline: _shared/run_poc.sh 2023-10-OpenLeverage_exp --match-path test/OpenLeverage_patch.sol -vv

interface IRewardVaultProxy {
    function admin() external view returns (address);
    function implementation() external view returns (address);
    function distributor() external view returns (address);
    function defaultExpireDuration() external view returns (uint64);
    function trancheIdx() external view returns (uint256);
    function initialize(address payable _admin, address _distributor, uint64 _defaultExpireDuration) external;
    function setImplementation(address implementation_) external;
    function newTranche(uint256 total, address token, uint64 startTime, uint64 endTime, uint128 ruleFlag)
        external
        payable;
    function updateTranche(uint256 trancheId, uint64 startTime, uint64 endTime, uint256 add) external payable;
    function tranches(uint256 id)
        external
        view
        returns (
            bytes32 merkleRoot,
            uint64 startTime,
            uint64 endTime,
            uint64 expireTime,
            uint256 total,
            uint256 tax,
            uint256 unDistribute,
            uint256 recycled,
            uint256 claimed,
            address provider,
            address token
        );
}

interface IToken {
    function balanceOf(address owner) external view returns (uint256);
}

/// Mirrors the bootstrap sequence of RewardVaultDelegator's constructor
/// (sources/RewardVaultDelegator_7bACB1/contracts_RewardVaultDelegator.sol:9-25):
/// admin = deployer, delegatecall initialize(), set implementation, then the real admin.
/// Same slot order as DelegatorInterface/Adminable: slot 0 implementation, slot 1 admin.
contract DelegatorBootstrap {
    address public implementation;
    address payable public admin;

    constructor(address payable _admin, address _distributor, uint64 _defaultExpireDuration, address implementation_) {
        admin = payable(msg.sender);
        (bool ok, bytes memory ret) = implementation_.delegatecall(
            abi.encodeWithSignature(
                "initialize(address,address,uint64)", _admin, _distributor, _defaultExpireDuration
            )
        );
        if (!ok) {
            assembly {
                revert(add(ret, 32), mload(ret))
            }
        }
        implementation = implementation_;
        admin = _admin;
    }

    fallback() external payable {
        (bool ok, bytes memory ret) = implementation.delegatecall(msg.data);
        assembly {
            switch ok
            case 0 { revert(add(ret, 32), mload(ret)) }
            default { return(add(ret, 32), mload(ret)) }
        }
    }
}

contract OpenLeveragePatchTest is Test {
    IRewardVaultProxy constant PROXY = IRewardVaultProxy(0x7bACB1c805CbbF7c4f74556a4B34FDE7793d0887);
    address constant IMPL = 0x3D11015d9044cAbBB2504448e37f20d0d56E36F8;
    address constant DEPLOYER = 0xE9547CF7E592F83C5141bB50648317e35D27D29B; // original admin
    string constant PATCHED_RUNTIME = "patch/runtime/0x3d11015d9044cabbb2504448e37f20d0d56e36f8.hex";

    address constant RACA = 0x12BB890508c125661E03b09EC06E404bc9289040;
    address constant BUSDT = 0xe9e7CEA3DedcA5984780Bafc599bD69ADd087D56;
    address constant OLE = 0xa865197A84E780957422237B5D152772654341F3;
    address constant CSIX = 0x04756126F044634C9a0f0E985e60c88a51ACC206;
    address constant BABY = 0x53E562b9B7E5E94b81f10e96Ee70Ad06df3D2657;
    address constant RACA_VICTIM = 0x2aB372EFd0eE550c1cca6459DDCD45Ba783B242B;
    address constant BUSDT_VICTIM = 0xe83c6E8FeeDDE85E72E810f82ee0943aa14Ed2f6;
    address constant CSIX_VICTIM = 0x2C8EEDA98a84a393e2DB66B013A0cDCA2F3693f2;

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 32_820_951);
        vm.label(address(PROXY), "RewardVaultDelegator");
        vm.label(IMPL, "RewardVault (impl)");
        vm.label(DEPLOYER, "openLeverageDeployer");
    }

    function _applyPatch() internal {
        vm.etch(IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    function _deployDrain() internal returns (OpenLeverageDrain drain) {
        drain = new OpenLeverageDrain{salt: bytes32(uint256(0x01e7))}();
        vm.label(address(drain), "OpenLeverageDrain");
    }

    /// Control: on the original implementation the same attack takes over the proxy and
    /// swaps everything it can reach for BNB.
    function test_vulnerable_reinitializeDrainsProxy() public {
        OpenLeverageDrain drain = _deployDrain();
        uint256 racaBefore = IToken(RACA).balanceOf(address(PROXY));
        uint256 victimBefore = IToken(RACA).balanceOf(RACA_VICTIM);

        drain.run();

        emit log_named_decimal_uint("vulnerable: attack contract BNB", address(drain).balance, 18);
        emit log_named_address("vulnerable: proxy admin after", PROXY.admin());
        emit log_named_decimal_uint("vulnerable: proxy RACA before", racaBefore, 18);
        emit log_named_decimal_uint("vulnerable: RACA victim lost", victimBefore - IToken(RACA).balanceOf(RACA_VICTIM), 18);
        assertEq(PROXY.admin(), address(drain), "admin hijacked");
        assertEq(PROXY.implementation(), address(drain), "implementation hijacked");
        assertEq(address(drain).balance, 37_136_665_551_377_188_920, "37.1367 BNB drained");
        assertEq(IToken(RACA).balanceOf(address(PROXY)), 0, "proxy RACA sold");
        assertLt(IToken(RACA).balanceOf(RACA_VICTIM), victimBefore, "victim's approved RACA pulled");
    }

    /// The patched implementation: initialize() reverts for the attacker, so admin is never
    /// overwritten and nothing is drained.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        OpenLeverageDrain drain = _deployDrain();

        address[5] memory tokens = [RACA, BUSDT, OLE, CSIX, BABY];
        uint256[5] memory proxyBefore;
        for (uint256 i; i < 5; ++i) proxyBefore[i] = IToken(tokens[i]).balanceOf(address(PROXY));
        uint256 racaVictimBefore = IToken(RACA).balanceOf(RACA_VICTIM);
        uint256 busdtVictimBefore = IToken(BUSDT).balanceOf(BUSDT_VICTIM);
        uint256 csixVictimBefore = IToken(CSIX).balanceOf(CSIX_VICTIM);

        vm.expectRevert(bytes("caller must be admin"));
        drain.run();

        emit log_named_decimal_uint("patched: attack contract BNB", address(drain).balance, 18);
        emit log_named_address("patched: proxy admin after", PROXY.admin());
        emit log_named_decimal_uint("patched: proxy RACA after", IToken(RACA).balanceOf(address(PROXY)), 18);
        assertEq(address(drain).balance, 0, "no BNB extracted");
        assertEq(PROXY.admin(), DEPLOYER, "admin unchanged");
        assertEq(PROXY.implementation(), IMPL, "implementation unchanged");
        for (uint256 i; i < 5; ++i) {
            assertEq(IToken(tokens[i]).balanceOf(address(PROXY)), proxyBefore[i], "proxy balance unchanged");
        }
        assertEq(IToken(RACA).balanceOf(RACA_VICTIM), racaVictimBefore, "RACA victim untouched");
        assertEq(IToken(BUSDT).balanceOf(BUSDT_VICTIM), busdtVictimBefore, "BUSDT victim untouched");
        assertEq(IToken(CSIX).balanceOf(CSIX_VICTIM), csixVictimBefore, "CSIX victim untouched");

        // Without the admin role the upgrade path stays closed as well.
        vm.expectRevert(bytes("caller must be admin"));
        PROXY.setImplementation(address(drain));
    }

    /// The delegator's bootstrap still works with the patched implementation: the constructor
    /// makes the deployer admin before delegatecalling initialize(), so the one legitimate call
    /// passes and the final admin is set. A later stranger call reverts; the admin's does not.
    function test_patched_deploymentInitializeStillWorks() public {
        _applyPatch();
        address payable realAdmin = payable(makeAddr("realAdmin"));
        address dist = makeAddr("distributor");

        IRewardVaultProxy fresh = IRewardVaultProxy(address(new DelegatorBootstrap(realAdmin, dist, 30 days, IMPL)));
        assertEq(fresh.admin(), realAdmin, "admin set by bootstrap");
        assertEq(fresh.distributor(), dist, "distributor initialized");
        assertEq(fresh.defaultExpireDuration(), 30 days, "expire duration initialized");

        vm.prank(makeAddr("stranger"));
        vm.expectRevert(bytes("caller must be admin"));
        fresh.initialize(payable(makeAddr("stranger")), dist, 1);
        assertEq(fresh.admin(), realAdmin, "stranger cannot re-initialize");

        // The live proxy's real admin can still call it (same check the constructor relies on).
        address liveDistributor = PROXY.distributor();
        uint64 liveExpire = PROXY.defaultExpireDuration();
        vm.prank(DEPLOYER);
        PROXY.initialize(payable(DEPLOYER), liveDistributor, liveExpire);
        assertEq(PROXY.admin(), DEPLOYER, "admin can still initialize");
        assertEq(PROXY.distributor(), liveDistributor);
    }

    /// Honest users are unaffected: a provider can still fund and reschedule a reward tranche
    /// through the live proxy running the patched implementation.
    function test_patched_rewardTrancheStillWorks() public {
        _applyPatch();
        address provider = makeAddr("provider");
        vm.deal(provider, 2 ether);
        uint256 idxBefore = PROXY.trancheIdx();
        uint64 start = uint64(block.timestamp + 1 days);
        uint64 end = start + 7 days;

        vm.prank(provider);
        PROXY.newTranche{value: 1 ether}(1 ether, address(0), start, end, 1);
        uint256 id = idxBefore + 1;
        assertEq(PROXY.trancheIdx(), id, "tranche created");
        (,,, uint64 expireTime, uint256 total,,,,, address p, address token) = PROXY.tranches(id);
        assertEq(p, provider);
        assertEq(token, address(0));
        assertEq(total, 1 ether);
        assertEq(expireTime, end + PROXY.defaultExpireDuration());

        vm.prank(provider);
        PROXY.updateTranche{value: 0.5 ether}(id, start + 1 hours, end + 1 hours, 0.5 ether);
        (, uint64 s2, uint64 e2,, uint256 total2,,,,,,) = PROXY.tranches(id);
        assertEq(s2, start + 1 hours);
        assertEq(e2, end + 1 hours);
        assertEq(total2, 1.5 ether, "top-up recorded");
    }
}
