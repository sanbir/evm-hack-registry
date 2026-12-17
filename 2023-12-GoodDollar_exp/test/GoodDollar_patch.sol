// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.10;

import "forge-std/Test.sol";
// The standalone exploit contract the EVM Playground replays (GoodDollarExploit +
// MaliciousStakingContract): the same attack as test/GoodDollar_exp.sol, moved out of
// the test harness so it can run against both versions.
import "./2023-12-GoodDollar.sol";

// Patch verification for the GoodDollar (Dec 2023) GoodFundManager exploit.
//
// The fix (patch/fix.diff, GoodDollar's own commit 5fd7504 "fix: dont allow untrusted
// staking contracts"): collectInterest() requires isActiveContract(addr) for every
// caller-supplied staking contract before calling collectUBIInterest() on it.
// patch/runtime/<address>.hex is the patched source (patch/src/...) compiled with the
// on-chain implementation's exact compiler settings, immutables carried over; it is built
// by crypto-training's scripts/build-poc-patch.mjs and is the same code the EVM
// Playground runs in "Patched" mode. It is etched over the GoodFundManager
// implementation behind the proxy 0x0c6C80D2...a5A.
//
// Run offline: _shared/run_poc.sh 2023-12-GoodDollar_exp -vv

interface IGoodFundManagerPatched {
    function collectInterest(address[] memory _stakingContracts, bool _forceAndWaiverRewards) external;
    function isActiveContract(address _contract) external view returns (bool);
    function activeContracts(uint256 i) external view returns (address);
    function getActiveContractsCount() external view returns (uint256);
    function lastCollectedInterest() external view returns (uint256);
    function lastCollectedInterestBlock() external view returns (uint256);
}

contract GoodDollarPatchTest is Test {
    address constant FUND_MANAGER_IMPL = 0x4A37A8D7cdb43D89b4DBD7ecFAEaF9bD39E24929;
    IGoodFundManagerPatched constant FUND_MANAGER = IGoodFundManagerPatched(0x0c6C80D2061afA35E160F3799411d83BDEEA0a5A);
    address constant RESERVE = 0xa150a825d425B36329D8294eeF8bD0fE68f8F6E0; // GDX / GoodReserveCDai
    IWETH constant WETH_TOKEN = IWETH(payable(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2));
    IERC20 constant DAI = IERC20(0x6B175474E89094C44Da98b954EedeAC495271d0F);
    IERC20 constant CDAI = IERC20(0x5d3a536E4D6DbD6114cc1Ead35777bAB948E3643);
    IERC20 constant GD = IERC20(0x67C5870b4A41D4Ebef24d2456547A03F1f3e094B);
    address constant ORIGINAL_EXPLOIT_CONTRACT = 0xF06Ab383528F51dA67E2b2407327731770156ED6;
    address constant PARTICIPANT = 0x6C08f56ff2B15dB7ddf2F123f5BFFB68e308161B;

    string constant PATCHED_RUNTIME = "patch/runtime/0x4a37a8d7cdb43d89b4dbd7ecfaeaf9bd39e24929.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8545", 18_802_014);
        vm.label(address(FUND_MANAGER), "GoodFundManager");
        vm.label(RESERVE, "GoodReserveCDai");
    }

    function _applyPatch() internal {
        vm.etch(FUND_MANAGER_IMPL, vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    /// Same setup as the Playground: deploy the exploit and pull the 0.123 WETH top-up
    /// through the original attack contract's pre-existing allowance (the PoC's vm.prank).
    /// CREATE2 because the fork state already has code at this test contract's first CREATE address.
    function _deployExploit() internal returns (GoodDollarExploit exploit) {
        exploit = new GoodDollarExploit{salt: bytes32(uint256(0x600d))}();
        vm.prank(ORIGINAL_EXPLOIT_CONTRACT);
        (bool ok,) = address(WETH_TOKEN).call(
            abi.encodeWithSignature("transferFrom(address,address,uint256)", PARTICIPANT, address(exploit), 123e15)
        );
        require(ok, "WETH top-up failed");
    }

    /// Control: on the original code the attack drains the reserve.
    function test_vulnerable_reserveDrained() public {
        uint256 reserveCdaiBefore = CDAI.balanceOf(RESERVE);
        GoodDollarExploit exploit = _deployExploit();
        exploit.attack();

        uint256 daiProfit = DAI.balanceOf(address(exploit));
        emit log_named_decimal_uint("vulnerable: exploit DAI profit", daiProfit, 18);
        emit log_named_decimal_uint("vulnerable: exploit G$ balance", GD.balanceOf(address(exploit)), 2);
        emit log_named_decimal_uint("vulnerable: reserve cDAI before", reserveCdaiBefore, 8);
        emit log_named_decimal_uint("vulnerable: reserve cDAI after", CDAI.balanceOf(RESERVE), 8);
        assertEq(daiProfit, 625_140_228_892_298_970_966_692, "attack keeps ~625,140 DAI");
        assertLt(CDAI.balanceOf(RESERVE), reserveCdaiBefore, "reserve lost cDAI");
    }

    /// The patched GoodFundManager: the same attack reverts at the registration check and
    /// the reserve keeps everything.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 reserveCdaiBefore = CDAI.balanceOf(RESERVE);
        uint256 gdSupplyBefore = GD.totalSupply();
        uint256 lastCollectedBefore = FUND_MANAGER.lastCollectedInterest();
        GoodDollarExploit exploit = _deployExploit();

        vm.expectRevert(bytes("collectInterest: not a dao contract"));
        exploit.attack();

        emit log_named_decimal_uint("patched: exploit DAI", DAI.balanceOf(address(exploit)), 18);
        emit log_named_decimal_uint("patched: reserve cDAI after", CDAI.balanceOf(RESERVE), 8);
        assertEq(DAI.balanceOf(address(exploit)), 0, "no DAI extracted");
        assertEq(GD.balanceOf(address(exploit)), 0, "no G$ extracted");
        assertEq(CDAI.balanceOf(RESERVE), reserveCdaiBefore, "reserve cDAI unchanged");
        assertEq(GD.totalSupply(), gdSupplyBefore, "no G$ minted");
        assertEq(FUND_MANAGER.lastCollectedInterest(), lastCollectedBefore, "no interest collection recorded");
    }

    /// The patch keeps the keeper path working for a staking contract the DAO registered.
    /// The fork snapshot only holds the GoodFundManager slots the attack read, so the DAO
    /// registration is written the way setStakingReward(0, staking, 0, 0, false) stores it:
    /// rewardsForStakingContract[staking] = Reward(0, block.number, 0xFFFFFFFF, false).
    function test_patched_registeredStakingContractStillCollects() public {
        _applyPatch();
        HonestStakingContract staking = new HonestStakingContract{salt: bytes32(uint256(0x600d))}();
        _register(address(staking), false);
        assertTrue(FUND_MANAGER.isActiveContract(address(staking)), "registered contract is active");
        assertFalse(FUND_MANAGER.isActiveContract(address(0xBEEF)), "unregistered address is not active");

        // The staking contract earned 1,000 DAI of interest, held as cDAI.
        deal(address(DAI), address(staking), 1_000e18);
        staking.mintInterest();
        uint256 interestCdai = CDAI.balanceOf(address(staking));
        assertGt(interestCdai, 0, "staking holds cDAI interest");

        uint256 reserveCdaiBefore = CDAI.balanceOf(RESERVE);
        uint256 gdSupplyBefore = GD.totalSupply();
        address[] memory list = new address[](1);
        list[0] = address(staking);
        vm.prank(makeAddr("keeper"));
        FUND_MANAGER.collectInterest(list, true);

        emit log_named_decimal_uint("patched: interest collected (cDAI)", CDAI.balanceOf(RESERVE) - reserveCdaiBefore, 8);
        emit log_named_decimal_uint("patched: UBI G$ minted", GD.totalSupply() - gdSupplyBefore, 2);
        assertEq(CDAI.balanceOf(RESERVE), reserveCdaiBefore + interestCdai, "interest reached the reserve");
        assertGt(GD.totalSupply(), gdSupplyBefore, "UBI minted");
        assertEq(FUND_MANAGER.lastCollectedInterest(), block.timestamp, "interest collection recorded");
    }

    /// Unregistered and blacklisted addresses are both rejected.
    function test_patched_unregisteredOrBlacklistedRejected() public {
        _applyPatch();
        HonestStakingContract staking = new HonestStakingContract{salt: bytes32(uint256(0x600d))}();
        address[] memory list = new address[](1);
        list[0] = address(staking);

        vm.expectRevert(bytes("collectInterest: not a dao contract"));
        FUND_MANAGER.collectInterest(list, true);

        _register(address(staking), true);
        assertFalse(FUND_MANAGER.isActiveContract(address(staking)), "blacklisted contract is not active");
        vm.expectRevert(bytes("collectInterest: not a dao contract"));
        FUND_MANAGER.collectInterest(list, true);
    }

    // GoodFundManager storage: Initializable (slot 0), ERC1967Upgrade gap (1-50), UUPS gap (51-100),
    // DAOContract dao/avatar/nameService (101-103) + gap (104-153), then lastCollectedInterest (154 = 0x9a),
    // lastCollectedInterestBlock (155), gasCostExceptInterestCollect, gdMintGasCost,
    // collectInterestTimeThreshold, interestMultiplier|minCollectInterestIntervalDays (159),
    // activeContracts (160), rewardsForStakingContract (161).
    uint256 constant REWARDS_SLOT = 161;

    function _register(address staking, bool blacklisted) internal {
        bytes32 slot = keccak256(abi.encode(staking, REWARDS_SLOT));
        uint256 packed = uint256(0) // blockReward (uint32)
            | (uint256(block.number) << 32) // blockStart (uint64)
            | (uint256(0xFFFFFFFF) << 96) // blockEnd (uint64)
            | ((blacklisted ? uint256(1) : 0) << 160); // isBlackListed
        vm.store(address(FUND_MANAGER), slot, bytes32(packed));
        (bool ok, bytes memory ret) = address(FUND_MANAGER).staticcall(
            abi.encodeWithSignature("rewardsForStakingContract(address)", staking)
        );
        require(ok, "getter failed");
        (uint32 reward, uint64 start, uint64 end_, bool bl) = abi.decode(ret, (uint32, uint64, uint64, bool));
        assertEq(reward, 0);
        assertEq(start, block.number, "registration slot is rewardsForStakingContract");
        assertEq(end_, 0xFFFFFFFF);
        assertEq(bl, blacklisted);
    }
}

/// A well-behaved staking contract: collectUBIInterest() only sends its accrued cDAI
/// interest to the reserve, as GoodDollar's staking contracts do.
contract HonestStakingContract {
    IERC20 constant DAI = IERC20(0x6B175474E89094C44Da98b954EedeAC495271d0F);
    ICErc20Delegate constant CDAI = ICErc20Delegate(payable(0x5d3a536E4D6DbD6114cc1Ead35777bAB948E3643));

    function mintInterest() external {
        DAI.approve(address(CDAI), type(uint256).max);
        CDAI.mint(DAI.balanceOf(address(this)));
    }

    function collectUBIInterest(address recipient) external returns (uint256, uint256, uint256) {
        uint256 amount = CDAI.balanceOf(address(this));
        CDAI.transfer(recipient, amount);
        return (amount, 0, 0);
    }
}
