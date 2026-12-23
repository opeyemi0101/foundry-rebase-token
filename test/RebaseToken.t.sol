// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {RebaseToken} from "../src/RebaseToken.sol";
import {Vault} from "../src/Vault.sol";
import {IRebaseToken} from "../src/interfaces/IRebaseToken.sol";

contract RebaseTokenTest is Test {
    RebaseToken public token;
    Vault public vault;

    address public owner = makeAddr("owner");
    address public user = makeAddr("user");
    address public user2 = makeAddr("user2");

    function setUp() public {
        vm.startPrank(owner);
        token = new RebaseToken();
        vault = new Vault(IRebaseToken(address(token)));
        token.grantMintAndBurnRole(address(vault));
        vm.stopPrank();

        vm.deal(owner, 1 ether);
        vm.prank(owner);
        (bool ok,) = payable(address(vault)).call{value: 1 ether}("");
        require(ok, "funding vault failed");
    }

    function _deposit(address who, uint256 amount) internal {
        vm.deal(who, amount); // give the user some ETH to deposit
        vm.prank(who);
        vault.deposit{value: amount}();
    }

    function testInterestGrowsLinearly(uint256 amount) public {
        amount = bound(amount, 1e5, type(uint96).max);
        _deposit(user, amount);

        uint256 start = token.balanceOf(user);
        assertEq(start, amount);

        vm.warp(block.timestamp + 1 days); // jump to date 
        uint256 afterDay1 = token.balanceOf(user);

        vm.warp(block.timestamp + 1 days);
        uint256 afterDay2 = token.balanceOf(user);

        assertGt(afterDay1, start);
        assertGt(afterDay2, afterDay1);
        assertApproxEqAbs(afterDay2 - afterDay1, afterDay1 - start, 1);
    }

    function testPrincipleBalanceDoesNotGrow() public {
        _deposit(user, 1 ether);
        vm.warp(block.timestamp + 1 days); // skip to the next day 

        assertEq(token.principleBalanceOf(user), 1 ether);
        assertGt(token.balanceOf(user), 1 ether);
    }

    function testRedeemStraightAfterDeposit() public {
        _deposit(user, 1 ether);
        assertEq(token.balanceOf(user), 1 ether);

        vm.prank(user);
        vault.redeem(type(uint256).max);

        assertEq(token.balanceOf(user), 0);
        assertEq(user.balance, 1 ether);
    }

    function testRedeemAfterTimePassed() public {
        _deposit(user, 1 ether);
        vm.warp(block.timestamp + 1 days);

        uint256 expected = token.balanceOf(user);
        assertGt(expected, 1 ether); // make sure interest has accrued

        vm.prank(user); // next call should be from that user 
        vault.redeem(type(uint256).max);

        assertEq(token.balanceOf(user), 0);
        assertEq(user.balance, expected);
    }

    function testInterestCanOnlyDecrease() public {
        uint256 initialRate = token.getInterestRate();

        vm.prank(owner);
        token.setInterestRate(initialRate - 1e10);
        uint256 currentRate = token.getInterestRate();
        assertEq(currentRate, initialRate - 1e10);

        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(
                RebaseToken.RebaseToken__InterestRateCanOnlyDecrease.selector, currentRate, currentRate
            )
        );
        token.setInterestRate(currentRate);

        vm.prank(owner);
        vm.expectRevert(
            abi.encodeWithSelector(
                RebaseToken.RebaseToken__InterestRateCanOnlyDecrease.selector, currentRate, initialRate
            )
        );
        token.setInterestRate(initialRate);

        assertEq(token.getInterestRate(), currentRate);
    }

    // ---------- rate-aware mint (needed for bridging) ----------

    function testMintUsesTheRateItIsGiven() public {
        address minter = makeAddr("minter");
        vm.prank(owner);
        token.grantMintAndBurnRole(minter);

        vm.prank(owner);
        token.setInterestRate(3e10); // global rate is now lower

        vm.prank(minter);
        token.mint(user, 1 ether, 5e10); // but this user keeps 5e10

        assertEq(token.getUserInterestRate(user), 5e10);
        assertEq(token.getInterestRate(), 3e10);
    }

    function testMintedRateKeepsEarning() public {
        address minter = makeAddr("minter");
        vm.prank(owner);
        token.grantMintAndBurnRole(minter);

        vm.prank(minter);
        token.mint(user, 1 ether, 5e10);

        vm.warp(block.timestamp + 1 days);

        // 1 ether * 5e10 * 86400 / 1e18 = 4.32e15 of interest
        assertEq(token.balanceOf(user), 1 ether + 4.32e15);
    }

    function testVaultDepositUsesCurrentGlobalRate() public {
        vm.prank(owner);
        token.setInterestRate(2e10);

        _deposit(user, 1 ether);

        assertEq(token.getUserInterestRate(user), 2e10);
    }

    function testEarlyDepositorKeepsHigherRate() public {
        _deposit(user, 1 ether);

        vm.prank(owner);
        token.setInterestRate(3e10);

        _deposit(user2, 1 ether);

        assertEq(token.getUserInterestRate(user), 5e10);
        assertEq(token.getUserInterestRate(user2), 3e10);
    }

    function testOnlyOwnerCanSetInterestRate() public {
        vm.prank(user);
        vm.expectRevert();
        token.setInterestRate(1e10);
    }

    function testOnlyOwnerCanGrantRole() public {
        vm.prank(user);
        vm.expectRevert();
        token.grantMintAndBurnRole(user);
    }

    function testCannotMintWithoutRole() public {
        vm.prank(user);
        vm.expectRevert();
        token.mint(user, 100, 5e10);
    }

    function testCannotBurnWithoutRole() public {
        _deposit(user, 1 ether);
        vm.prank(user);
        vm.expectRevert();
        token.burn(user, 100);
    }

    function testTransferGivesRecipientSenderRate() public {
        _deposit(user, 1 ether);
        vm.warp(block.timestamp + 1 days);

        vm.prank(user);
        token.transfer(user2, 0.5 ether);

        assertEq(token.getUserInterestRate(user2), token.getUserInterestRate(user));
        assertEq(token.balanceOf(user2), 0.5 ether);
    }

    function testTransferMaxSendsWholeBalanceWithInterest() public {
        _deposit(user, 1 ether);
        vm.warp(block.timestamp + 1 days);
        uint256 expected = token.balanceOf(user);

        vm.prank(user);
        token.transfer(user2, type(uint256).max);

        assertEq(token.balanceOf(user), 0);
        assertEq(token.balanceOf(user2), expected);
    }

    function testTransferFromWithApproval() public {
        _deposit(user, 1 ether);

        vm.prank(user);
        token.approve(user2, 0.5 ether);

        vm.prank(user2);
        token.transferFrom(user, user2, 0.5 ether);

        assertEq(token.balanceOf(user2), 0.5 ether);
    }

    function testPartialRedeem() public {
        _deposit(user, 1 ether);

        vm.prank(user);
        vault.redeem(0.4 ether);

        assertEq(user.balance, 0.4 ether);
        assertEq(token.balanceOf(user), 0.6 ether);
    }
}
