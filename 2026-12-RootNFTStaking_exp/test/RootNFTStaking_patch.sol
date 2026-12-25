// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.27;

import "forge-std/Test.sol";
import {Exploit} from "./2026-12-RootNFTStaking.sol";

// Patch verification for the RootNFTStaking withdraw() re-entrancy drain (BNB Chain, 2026-12-14).
//
// The fix (patch/fix.diff): withdraw() writes user.rewardDebt BEFORE handing the staked NFT back,
// instead of after the nftToken.safeTransferFrom receiver callback. By the time onERC1155Received
// fires, rewardDebt already equals amountStaked * accRewardPerShare / 1e12 for the reduced stake,
// so a re-entrant withdraw() sees pending == 0 and pays nothing. Only statement ordering changes;
// no storage, modifier or interface change. patch/runtime/<address>.hex is the patched source
// compiled with the on-chain contract's exact settings (solc 0.5.17, optimizer off — the original
// source reproduces the deployed bytecode); crypto-training's scripts/build-poc-patch.mjs builds
// it, and it is the same code the EVM Playground runs in "Patched" mode.
//
// Run offline: _shared/run-poc/run_poc.sh 2026-12-RootNFTStaking_exp --match-path test/RootNFTStaking_patch.sol -vv

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function transfer(address, uint256) external returns (bool);
}

interface IERC1155 {
    function balanceOf(address, uint256) external view returns (uint256);
    function setApprovalForAll(address, bool) external;
}

interface IShard is IERC20 {
    function artId() external view returns (uint256);
    function feeRate() external view returns (uint256);
}

interface IStaking {
    function poolInfo(uint256) external view returns (uint256 artId, uint256 allocationPoints, uint256, uint256);
    function userInfo(uint256, address) external view returns (uint256 amountStaked, uint256 rewardDebt);
    function totalAllocationPoints() external view returns (uint256);
    function deposit(uint256 poolId, uint256 amount) external;
    function withdraw(uint256 poolId, uint256 amount) external;
    function updatePool(uint256 poolId) external;
}

interface IPair {
    function getReserves() external view returns (uint112, uint112, uint32);
    function swap(uint256, uint256, address, bytes calldata) external;
}

interface IRouter {
    function getAmountOut(uint256, uint256, uint256) external pure returns (uint256);
}

IERC20 constant WBNB = IERC20(0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c);
IStaking constant STAKING = IStaking(0x9B64414532837CE2A72c19e4F7DfDaB8d234BEC2);
IERC1155 constant NFT = IERC1155(0x7Ac8bF2a85F3f6a108c99C783c2229Abd75cC9cf);
IShard constant SHARFT = IShard(0x8AB5DBC7A52ba9695e9e84f858E3aa8964b11E5c);
IPair constant PAIR = IPair(0x681026Cb67022C5f3ADca0f4fF68aAd36f1976e9);
IRouter constant ROUTER = IRouter(0x10ED43C718714eb63d5aA57B78B54704E256024E);

// An honest staker: forges NFTs, stakes them, has WBNB rewards accrue, and withdraws. Its
// onERC1155Received does NOT re-enter — a well-behaved participant. Used to show the patched
// withdraw() still pays rewards and returns NFTs. The WBNB is dealt (no flash loan) because the
// honest path has nothing to repay; the SHARFT flash-swap stays because it is how NFTs are forged.
contract HonestStaker {
    uint256 constant NFTS = 40;
    uint256 constant SHARFT_BUY = 0.32 ether;
    uint256 public poolId;
    uint256 public artId;
    uint256 donation;

    function run(uint256 _donation) external returns (int256 net) {
        donation = _donation;
        NFT.setApprovalForAll(address(STAKING), true);
        NFT.setApprovalForAll(address(SHARFT), true);
        artId = SHARFT.artId();
        while (true) {
            (uint256 id,,,) = STAKING.poolInfo(poolId);
            if (id == artId) break;
            poolId++;
        }
        uint256 before = WBNB.balanceOf(address(this));
        (uint256 r0, uint256 r1,) = PAIR.getReserves();
        WBNB.transfer(address(PAIR), SHARFT_BUY);
        PAIR.swap(ROUTER.getAmountOut(SHARFT_BUY, r1, r0), 0, address(this), "");
        uint256 short = NFTS * forgeCost() - SHARFT.balanceOf(address(this));
        PAIR.swap(grossUp(short), 0, address(this), "1");
        net = int256(WBNB.balanceOf(address(this))) - int256(before);
    }

    function pancakeCall(address, uint256 borrowed, uint256, bytes calldata) external {
        require(msg.sender == address(PAIR), "pair");
        shard(0x2d3ca4e8); // SHARFT -> NFTs
        STAKING.deposit(poolId, NFTS);
        WBNB.transfer(address(STAKING), donation); // create a real reward
        STAKING.withdraw(poolId, NFTS); // honest full withdraw: pays pending once, returns the NFTs
        shard(0xc9d7f61f); // NFTs -> SHARFT
        SHARFT.transfer(address(PAIR), grossUp(borrowed * 10000 / 9975 + 1));
    }

    function onERC1155Received(address, address, uint256, uint256, bytes calldata) external pure returns (bytes4) {
        return this.onERC1155Received.selector; // benign: no re-entry
    }

    function forgeCost() internal view returns (uint256) {
        (bool ok, bytes memory ret) = address(SHARFT).staticcall(abi.encodeWithSelector(0xf3dd0adc));
        require(ok);
        return abi.decode(ret, (uint256));
    }

    function shard(bytes4 selector) internal {
        (bool ok,) = address(SHARFT).call(abi.encodeWithSelector(selector, NFTS));
        require(ok, "SHARFT call failed");
    }

    function grossUp(uint256 net) internal view returns (uint256) {
        return net * 10000 / (10000 - SHARFT.feeRate()) + 1;
    }
}

contract RootNFTStakingPatchTest is Test {
    address constant ATTACKER = 0x1111111111111111111111111111111111111111; // Exploit's payee
    string constant PATCHED_RUNTIME = "patch/runtime/0x9b64414532837ce2a72c19e4f7dfdab8d234bec2.hex";

    function setUp() public {
        vm.createSelectFork("http://127.0.0.1:8546", 139373438);
        vm.label(address(WBNB), "WBNB");
        vm.label(address(STAKING), "RootNFTStaking");
        vm.label(address(NFT), "ROOT NFT");
        vm.label(address(SHARFT), "SHARFT");
        vm.label(address(PAIR), "SHARFT/WBNB pair");
    }

    function _applyPatch() internal {
        vm.etch(address(STAKING), vm.parseBytes(vm.trim(vm.readFile(PATCHED_RUNTIME))));
    }

    // ------------------------------------------------------------------
    // The Playground exploit (test/2026-12-RootNFTStaking.sol), unchanged
    // ------------------------------------------------------------------

    /// Control: on the original code the Playground exploit drains the staking contract's WBNB.
    function test_vulnerable_exploitDrainsStaking() public {
        uint256 stakingBefore = WBNB.balanceOf(address(STAKING));
        Exploit exploit = new Exploit();
        exploit.run();
        uint256 gain = WBNB.balanceOf(ATTACKER);
        emit log_named_decimal_uint("vulnerable: attacker WBNB gain", gain, 18);
        emit log_named_decimal_uint("vulnerable: staking WBNB before", stakingBefore, 18);
        emit log_named_decimal_uint("vulnerable: staking WBNB after", WBNB.balanceOf(address(STAKING)), 18);
        assertGt(gain, 7 ether, "vulnerable: staking should be drained to the attacker");
        assertEq(WBNB.balanceOf(address(STAKING)), 0, "vulnerable: staking emptied");
    }

    /// Patched code: the same exploit cannot re-enter, so it only claims the attacker's fair share,
    /// cannot repay the flash loan, and the whole attack reverts. The attacker gets nothing and the
    /// staking contract keeps its WBNB.
    function test_patched_exploitBlocked() public {
        _applyPatch();
        uint256 stakingBefore = WBNB.balanceOf(address(STAKING));
        Exploit exploit = new Exploit();
        vm.expectRevert();
        exploit.run();
        emit log_named_decimal_uint("patched: attacker WBNB gain", WBNB.balanceOf(ATTACKER), 18);
        emit log_named_decimal_uint("patched: staking WBNB after", WBNB.balanceOf(address(STAKING)), 18);
        assertEq(WBNB.balanceOf(ATTACKER), 0, "patched: attacker gains nothing");
        assertEq(WBNB.balanceOf(address(STAKING)), stakingBefore, "patched: staking WBNB untouched");
    }

    // ------------------------------------------------------------------
    // Functionality on the patched code
    // ------------------------------------------------------------------

    /// An honest staker on the patched contract: it forges 40 NFTs, stakes, a real WBNB reward
    /// accrues, and it withdraws. The honest round trip pays only the staker's pro-rata share
    /// (so it does NOT profit from the donation — exactly like the vulnerable control, no drain),
    /// the staking contract keeps WBNB for the other stakers, and the NFTs come back out.
    function test_patched_honestStakingStillWorks() public {
        _applyPatch();
        uint256 stakingBefore = WBNB.balanceOf(address(STAKING));
        uint256 donation = 20 ether;

        HonestStaker staker = new HonestStaker();
        deal(address(WBNB), address(staker), donation + 0.32 ether);
        int256 net = staker.run(donation);

        emit log_named_decimal_int("patched: honest staker net WBNB", net, 18);
        emit log_named_decimal_uint("patched: staking WBNB after honest round trip", WBNB.balanceOf(address(STAKING)), 18);

        // The staker claimed a positive reward (its pro-rata share of the 20 WBNB donation)...
        assertLt(net, int256(0), "honest staker does not profit (only its fair share is paid)");
        assertGt(net, -int256(donation + 0.32 ether), "honest staker was paid a non-zero reward");
        // ...the contract is NOT drained: it keeps the pre-existing rewards plus the donation remainder.
        assertGt(WBNB.balanceOf(address(STAKING)), stakingBefore, "staking keeps the other stakers' WBNB");
        // ...and the forged NFTs were returned (unwound back into SHARFT), so none are stuck in the staker.
        assertEq(NFT.balanceOf(address(staker), staker.artId()), 0, "NFTs returned and unwound");
    }
}
