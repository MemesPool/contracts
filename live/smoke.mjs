// Live smoke test for FeeTierHook on Elysium (chain 99901).
// Opens a HYPE/MONTRA pool through the hook, adds ~0.01 HYPE of liquidity via PositionManager, does one tiny swap,
// collects fees, removes all liquidity and burns the position NFT. Every value-bearing/any tx goes through guarded().
//
//   DRY=1 node smoke.mjs      preflight + simulations only, sends nothing
//   node smoke.mjs            real run (needs DEPLOYER_PRIVATE_KEY in ../.env)
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  createPublicClient, createWalletClient, http, defineChain, parseEther, formatEther, encodeAbiParameters,
  encodeFunctionData, keccak256, concatHex, parseAbi, getAddress, zeroAddress, maxUint256,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";

const here = dirname(fileURLToPath(import.meta.url));
const DRY = process.env.DRY === "1";
const OUT = join(here, "..", "deployments", "elysium-smoketest-2026-12-02.json");

const env = Object.fromEntries(
  readFileSync(join(here, "..", ".env"), "utf8").split("\n").filter((l) => l.includes("=") && !l.startsWith("#"))
    .map((l) => [l.slice(0, l.indexOf("=")).trim(), l.slice(l.indexOf("=") + 1).trim()]),
);
const RPC = process.env.ELYSIUM_RPC_URL || env.ELYSIUM_RPC_URL || "https://rpc.elysium.kinetiq.xyz";

const A = {
  PM: "0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1", POSM: "0x1d1C51b9d07fD27d36412A2b66CC23D19Eb3E518",
  UR: "0x1B341FDD55d56F8E08409A2C25DDFad93Eb03C1a", SV: "0x27eD73aE0652fdCf71d6793412A7525f32bE9dfE",
  QUOTER: "0x379F556c5a748BD7Cc9baF0F7A344094Ac1814f5", PERMIT2: "0x000000000022D473030F116dDEE9F6B43aC78BA3",
  HOOK: "0x24DB6c3058E518Df626d07A79d7707Cbd804e000", MONTRA: "0x063F7Cc5339f92a5FD7BaF3D22233044FdA1F327",
  KNTQ: "0xe45a355d9e9cAd2aD85F2d03E3eE3102A036acF0",
};
const ZERO = zeroAddress;
const WALLET = "0xFa6727F6f376a522d0F717b634E2b4673E7C20C6";

// budget (hard caps)
const CAP_VALUE = parseEther("0.02"); // gross HYPE msg.value across all txs (liquidity + swaps)
const CAP_GAS = parseEther("0.01"); // gross gas budget (limit*maxFee) across all txs
const FEE = 4000, TS = FEE / 50; // 0.40% tier, tickSpacing 80
const BUY_HYPE = parseEther("0.0056"); // acquire MONTRA for the LP side
const LP_HYPE_TARGET = parseEther("0.005"); // HYPE side of the position (total ~0.01 HYPE of liquidity)
const FEE_SWAP_HYPE = parseEther("0.0001"); // the one tiny fee-earning swap

const chain = defineChain({ id: 99901, name: "Elysium", nativeCurrency: { name: "HYPE", symbol: "HYPE", decimals: 18 }, rpcUrls: { default: { http: [RPC] } } });
const pub = createPublicClient({ chain, transport: http(RPC) });
const account = DRY ? null : privateKeyToAccount(env.DEPLOYER_PRIVATE_KEY);
if (account && getAddress(account.address) !== getAddress(WALLET)) throw new Error("key does not match expected wallet");
const wallet = account ? createWalletClient({ account, chain, transport: http(RPC) }) : null;

const keyT = "(address currency0,address currency1,uint24 fee,int24 tickSpacing,address hooks)";
const abi = parseAbi([
  "function balanceOf(address) view returns (uint256)",
  "function approve(address,uint256) returns (bool)",
  "function allowance(address,address) view returns (uint256)",
  "function getSlot0(bytes32) view returns (uint160 sqrtPriceX96,int24 tick,uint24 protocolFee,uint24 lpFee)",
  "function getLiquidity(bytes32) view returns (uint128)",
  "function getFeeGrowthGlobals(bytes32) view returns (uint256,uint256)",
  `function checkKey(${keyT} key) view returns (bool ok,bytes4 reason,address token,address pair)`,
  "function isRegistered(bytes32) view returns (bool)",
  "function poolCount() view returns (uint256)",
  "function getTokenPoolIds(address,uint256,uint256) view returns (bytes32[])",
  "function poolRecord(bytes32) view returns ((address token,uint40 openedAt,uint24 fee,int24 tickSpacing,bool exists,address pair,address initializer))",
  "function nextTokenId() view returns (uint256)",
  "function ownerOf(uint256) view returns (address)",
  "function getPositionLiquidity(uint256) view returns (uint128)",
  `function initializePool(${keyT} key,uint160 sqrtPriceX96) payable returns (int24)`,
  "function modifyLiquidities(bytes unlockData,uint256 deadline) payable",
  "function multicall(bytes[] data) payable returns (bytes[])",
  "function execute(bytes commands,bytes[] inputs,uint256 deadline) payable",
  "function permit2Approve(address,address,uint160,uint48)",
  "function approve(address token,address spender,uint160 amount,uint48 expiration)",
  `function quoteExactInputSingle(((address,address,uint24,int24,address),bool,uint128,bytes)) returns (uint256 amountOut,uint256 gasEstimate)`,
]);

const poolIdOf = (k) => keccak256(encodeAbiParameters([{ type: "tuple", components: keyComps() }], [k]));
function keyComps() {
  return [{ name: "currency0", type: "address" }, { name: "currency1", type: "address" }, { name: "fee", type: "uint24" }, { name: "tickSpacing", type: "int24" }, { name: "hooks", type: "address" }];
}
const keyType = { type: "tuple", components: keyComps() };

// pair: HYPE (address(0)) is currency0, MONTRA currency1
const ourKey = { currency0: ZERO, currency1: A.MONTRA, fee: FEE, tickSpacing: TS, hooks: A.HOOK };
const ourId = poolIdOf(ourKey);

// ----- results log -----
const log = { network: "Elysium", chainId: 99901, date: "2026-12-02", dryRun: DRY, wallet: WALLET, hook: A.HOOK, pair: "HYPE/MONTRA",
  fee: FEE, tickSpacing: TS, poolId: ourId, caps: { valueHYPE: formatEther(CAP_VALUE), gasHYPE: formatEther(CAP_GAS) }, steps: [] };
const save = () => writeFileSync(OUT, JSON.stringify(log, (_, v) => (typeof v === "bigint" ? v.toString() : v), 2) + "\n");
const say = (...a) => console.log(...a);

// ----- the single guard: every tx goes through here -----
let valueSent = 0n, gasReserved = 0n, gasSpent = 0n;
async function guarded(label, to, data, value = 0n) {
  if (valueSent + value > CAP_VALUE) throw new Error(`BUDGET GUARD: ${label} value ${formatEther(value)} would push total ${formatEther(valueSent + value)} over cap ${formatEther(CAP_VALUE)}`);
  const req = { account: WALLET, to, data, value };
  await pub.call(req); // simulate; throws on revert
  const gas = ((await pub.estimateGas(req)) * 125n) / 100n;
  const fees = await pub.estimateFeesPerGas(); // live fees, never hardcoded
  const maxFee = fees.maxFeePerGas ?? fees.gasPrice;
  const worst = gas * maxFee;
  if (gasReserved + worst > CAP_GAS) throw new Error(`BUDGET GUARD: ${label} gas ${formatEther(worst)} would push gas reserve over cap ${formatEther(CAP_GAS)}`);
  const step = { label, to, valueHYPE: formatEther(value), gasLimit: gas, maxFeePerGasGwei: Number(maxFee) / 1e9 };
  if (DRY) { step.simulated = true; log.steps.push(step); save(); say(`[dry] ${label}: ok, gas ~${gas}, value ${formatEther(value)}`); return null; }
  valueSent += value; gasReserved += worst;
  const hash = await wallet.sendTransaction({ to, data, value, gas, ...(fees.maxFeePerGas ? { maxFeePerGas: fees.maxFeePerGas, maxPriorityFeePerGas: fees.maxPriorityFeePerGas } : { gasPrice: fees.gasPrice }) });
  const r = await pub.waitForTransactionReceipt({ hash });
  const gasCost = r.gasUsed * r.effectiveGasPrice;
  gasSpent += gasCost;
  Object.assign(step, { txHash: hash, status: r.status, block: r.blockNumber, gasUsed: r.gasUsed, effectiveGasPriceGwei: Number(r.effectiveGasPrice) / 1e9, gasCostHYPE: formatEther(gasCost) });
  log.steps.push(step); save();
  say(`[tx] ${label}: ${hash} status=${r.status} gas=${r.gasUsed} cost=${formatEther(gasCost)} HYPE`);
  if (r.status !== "success") throw new Error(`tx reverted: ${label} ${hash}`);
  return r;
}

const bal = async () => ({ hype: await pub.getBalance({ address: WALLET }), montra: await pub.readContract({ address: A.MONTRA, abi, functionName: "balanceOf", args: [WALLET] }) });
const slot0 = (id) => pub.readContract({ address: A.SV, abi, functionName: "getSlot0", args: [id] });
const liq = (id) => pub.readContract({ address: A.SV, abi, functionName: "getLiquidity", args: [id] });
const fmt = (b) => `HYPE ${formatEther(b.hype)} MONTRA ${formatEther(b.montra)}`;
const note = (k, v) => { log[k] = v; save(); };

// ----- encoders -----
const enc = (types, vals) => encodeAbiParameters(types, vals);
const actionsHex = (arr) => "0x" + arr.map((a) => a.toString(16).padStart(2, "0")).join("");
const unlock = (acts, params) => enc([{ type: "bytes" }, { type: "bytes[]" }], [actionsHex(acts), params]);
const modLiq = (acts, params, deadline) => encodeFunctionData({ abi, functionName: "modifyLiquidities", args: [unlock(acts, params), deadline] });
const T = { key: keyType, addr: { type: "address" }, u256: { type: "uint256" }, u128: { type: "uint128" }, i24: { type: "int24" }, bytes: { type: "bytes" }, bool: { type: "bool" } };

function swapData(key, zeroForOne, amountIn, minOut, deadline) {
  const swapParams = enc([{ type: "tuple", components: [{ name: "poolKey", ...keyType }, { name: "zeroForOne", type: "bool" }, { name: "amountIn", type: "uint128" }, { name: "amountOutMinimum", type: "uint128" }, { name: "minHopPriceX36", type: "uint256" }, { name: "hookData", type: "bytes" }] }],
    [{ poolKey: key, zeroForOne, amountIn, amountOutMinimum: minOut, minHopPriceX36: 0n, hookData: "0x" }]);
  const inC = zeroForOne ? key.currency0 : key.currency1, outC = zeroForOne ? key.currency1 : key.currency0;
  const settle = enc([T.addr, T.u128], [inC, amountIn]);
  const take = enc([T.addr, T.u128], [outC, minOut]);
  const v4 = unlock([0x06, 0x0c, 0x0f], [swapParams, settle, take]);
  return encodeFunctionData({ abi, functionName: "execute", args: ["0x10", [v4], deadline] });
}
const quote = async (key, zeroForOne, amountIn) => {
  const r = await pub.simulateContract({ address: A.QUOTER, abi, functionName: "quoteExactInputSingle", args: [[[key.currency0, key.currency1, key.fee, key.tickSpacing, key.hooks], zeroForOne, amountIn, "0x"]] });
  return r.result[0];
};

// ----- math (full range) -----
const Q96 = 1n << 96n;
const SQRT_MIN = 4295128739n, SQRT_MAX = 1461446703485210103287273052203988822378723970342n;
const liqFromAmount0 = (a0, sp) => (a0 * ((sp * SQRT_MAX) / Q96)) / (SQRT_MAX - sp);
const amt0 = (L, sp) => (L * Q96 * (SQRT_MAX - sp)) / SQRT_MAX / sp;
const amt1 = (L, sp) => (L * (sp - SQRT_MIN)) / Q96;
const usable = (ts) => ({ lo: Math.ceil(-887272 / ts) * ts, hi: Math.floor(887272 / ts) * ts });
const tickPriceHYPEperMONTRA = (t) => Math.pow(1.0001, t);

async function main() {
  const t0 = await pub.getBlockNumber();
  say("chain", await pub.getChainId(), "block", t0, DRY ? "(DRY RUN)" : "(LIVE)");
  const b0 = await bal(); say("start balances:", fmt(b0)); note("balancesBefore", { hypeWei: b0.hype, montraWei: b0.montra });
  if (b0.hype < parseEther("0.03")) throw new Error(`wallet HYPE too low: need ~0.03 (0.02 value cap + gas), have ${formatEther(b0.hype)}`);

  // preflight: key checks
  const ck = await pub.readContract({ address: A.HOOK, abi, functionName: "checkKey", args: [ourKey] });
  say("checkKey:", ck); if (!ck[0]) throw new Error("hook.checkKey rejects our key: " + ck[1]);
  if (ck[2].toLowerCase() !== A.MONTRA.toLowerCase() || ck[3] !== ZERO) throw new Error("hook labels token/pair unexpectedly " + ck);
  const ourS0 = await slot0(ourId); if (ourS0[0] !== 0n) throw new Error("our pool already initialized, abort");
  note("preflight", { checkKey: { ok: ck[0], token: ck[2], pair: ck[3] }, tierNote: "no HYPE/MONTRA pool exists at fee 4000 (any hook); FeeTierHook has 0 pools" });

  // reference prices
  const REF = { id: "0x7770161dc0", full: null };
  const refKey = { currency0: ZERO, currency1: A.MONTRA, fee: 10000, tickSpacing: 200, hooks: "0x506f3dfba030abd60f1e5c9ac0815d67aff614c0" };
  const refId = poolIdOf(refKey);
  if (!refId.startsWith("0x7770161dc0")) throw new Error("ref id mismatch " + refId);
  const [ref, refLiq] = [await slot0(refId), await liq(refId)];
  const plainKey = { currency0: ZERO, currency1: A.MONTRA, fee: 10000, tickSpacing: 200, hooks: ZERO };
  const plainId = poolIdOf(plainKey);
  const [plain, plainLiq] = [await slot0(plainId), await liq(plainId)];
  // cross-route: MONTRA/KNTQ launch pool (graduated, stage 4) x HYPE/KNTQ 0.3% pool
  const mk = "0x3e373dfe40db272433dca58527abac38dbd7acb0b6c92090c202a1eac7272a1d";
  const mkS = await slot0(mk); // MONTRA(c0)/KNTQ(c1): KNTQ per MONTRA
  const hk = "0xf9b8a9101438145d62c9f03156b203c6c573931167e2d36f9061a32575706c8a";
  const hkS = await slot0(hk); // HYPE(c0)/KNTQ(c1): KNTQ per HYPE
  const px = (t) => tickPriceHYPEperMONTRA(t);
  const montraPerHype_ref = px(ref[1]);
  const montraPerHype_cross = px(hkS[1]) / px(mkS[1]);
  say(`ref pool ${refId.slice(0, 12)} liq ${refLiq} tick ${ref[1]} -> ${montraPerHype_ref.toFixed(1)} MONTRA/HYPE`);
  say(`plain pool ${plainId.slice(0, 12)} liq ${plainLiq} tick ${plain[1]} -> ${px(plain[1]).toFixed(1)}`);
  say(`cross route (HYPE/KNTQ x MONTRA/KNTQ) -> ${montraPerHype_cross.toFixed(1)}`);
  if (Math.abs(ref[1] - plain[1]) > 100) throw new Error("reference vs plain pool tick diverge >1%");
  if (Math.abs(montraPerHype_ref / montraPerHype_cross - 1) > 0.02) throw new Error("reference vs cross-route price diverge >2%");
  note("priceReference", { pool: refId, tick: ref[1], sqrtPriceX96: ref[0], liquidity: refLiq, montraPerHype: montraPerHype_ref, plainPoolTick: plain[1], crossRouteMontraPerHype: montraPerHype_cross, note: "deepest existing HYPE/MONTRA pool; cross-checked against MONTRA/KNTQ (stage-4 launch pool) x HYPE/KNTQ" });

  // size the LP
  const sp0 = ref[0];
  const L = liqFromAmount0(LP_HYPE_TARGET, sp0);
  const need0 = amt0(L, sp0), need1 = amt1(L, sp0);
  say(`LP plan: L=${L} HYPE ${formatEther(need0)} MONTRA ${formatEther(need1)}`);

  // ===== step 1: buy MONTRA in the plain pool =====
  const buyQuote = await quote(plainKey, true, BUY_HYPE);
  say("buy quote:", formatEther(BUY_HYPE), "HYPE ->", formatEther(buyQuote), "MONTRA");
  if (buyQuote < (need1 * 103n) / 100n) throw new Error("buy would not cover the LP MONTRA side with margin");
  let deadline = BigInt(Math.floor(Date.now() / 1000) + 600);
  await guarded("1 buy MONTRA (plain 1% pool)", A.UR, swapData(plainKey, true, BUY_HYPE, (buyQuote * 99n) / 100n, deadline), BUY_HYPE);
  const b1 = DRY ? b0 : await bal(); say("after buy:", fmt(b1));
  if (!DRY && b1.montra < need1 * 102n / 100n) throw new Error("not enough MONTRA after buy");

  // ===== step 2: approvals (Permit2 route) =====
  const approveAmt = (need1 * 103n) / 100n;
  await guarded("2a MONTRA.approve(Permit2)", A.MONTRA, encodeFunctionData({ abi, functionName: "approve", args: [A.PERMIT2, approveAmt] }));
  await guarded("2b Permit2.approve(MONTRA->PositionManager)", A.PERMIT2, encodeFunctionData({ abi, functionName: "approve", args: [A.MONTRA, A.POSM, approveAmt, Math.floor(Date.now() / 1000) + 1800] }));

  // ===== step 3: open pool + mint, atomic through PositionManager.multicall =====
  const { lo, hi } = usable(TS);
  const refNow = await slot0(refId); // re-read at the last moment
  if (refNow[0] !== sp0 && Math.abs(refNow[1] - ref[1]) > 50) throw new Error("reference price moved >0.5% since preflight, abort");
  const sqrtInit = refNow[0];
  const tokenId = await pub.readContract({ address: A.POSM, abi, functionName: "nextTokenId" });
  const L2 = liqFromAmount0(LP_HYPE_TARGET, sqrtInit);
  const max0 = (amt0(L2, sqrtInit) * 103n) / 100n, max1 = (amt1(L2, sqrtInit) * 103n) / 100n;
  const mintParams = enc([keyType, T.i24, T.i24, T.u256, T.u128, T.u128, T.addr, T.bytes], [ourKey, lo, hi, L2, max0, max1, WALLET, "0x"]);
  const settlePair = enc([T.addr, T.addr], [ZERO, A.MONTRA]);
  const sweep = enc([T.addr, T.addr], [ZERO, WALLET]);
  deadline = BigInt(Math.floor(Date.now() / 1000) + 600);
  const initCall = encodeFunctionData({ abi, functionName: "initializePool", args: [ourKey, sqrtInit] });
  const mintCall = modLiq([0x02, 0x0d, 0x14], [mintParams, settlePair, sweep], deadline);
  const openData = encodeFunctionData({ abi, functionName: "multicall", args: [[initCall, mintCall]] });
  note("open", { sqrtPriceX96: sqrtInit, tickLower: lo, tickUpper: hi, liquidity: L2, hypeMaxWei: max0, montraMaxWei: max1, expectedTokenId: tokenId });
  await guarded("3 open pool via hook + mint full-range position", A.POSM, openData, max0);
  if (DRY) { say("[dry] stopping before steps needing live state; preflight + sims ok"); save(); return; }

  // read state
  const reg = await pub.readContract({ address: A.HOOK, abi, functionName: "isRegistered", args: [ourId] });
  const rec = await pub.readContract({ address: A.HOOK, abi, functionName: "poolRecord", args: [ourId] });
  const cnt = await pub.readContract({ address: A.HOOK, abi, functionName: "poolCount" });
  const tIds = await pub.readContract({ address: A.HOOK, abi, functionName: "getTokenPoolIds", args: [A.MONTRA, 0n, 10n] });
  const s0 = await slot0(ourId), poolLiq = await liq(ourId);
  const owner = await pub.readContract({ address: A.POSM, abi, functionName: "ownerOf", args: [tokenId] });
  const posLiq = await pub.readContract({ address: A.POSM, abi, functionName: "getPositionLiquidity", args: [tokenId] });
  const b3 = await bal();
  say(`after open: registered=${reg} count=${cnt} slot0.tick=${s0[1]} sqrtMatchesRef=${s0[0] === sqrtInit} poolLiq=${poolLiq} posLiq=${posLiq} owner=${owner}`);
  say("balances:", fmt(b3));
  if (!reg || s0[0] !== sqrtInit || posLiq !== L2 || owner.toLowerCase() !== WALLET.toLowerCase()) throw new Error("post-open state mismatch");
  note("afterOpen", { tokenId, registered: reg, poolCount: cnt, record: rec, tokenPoolIds: tIds, slot0Tick: s0[1], poolLiquidity: poolLiq, positionLiquidity: posLiq, owner, balances: { hypeWei: b3.hype, montraWei: b3.montra } });

  // ===== step 4: one tiny swap through our pool (HYPE -> MONTRA), fee accrues to our position =====
  const q4 = await quote(ourKey, true, FEE_SWAP_HYPE);
  say("swap quote:", formatEther(FEE_SWAP_HYPE), "HYPE ->", formatEther(q4), "MONTRA");
  const fgBefore = await pub.readContract({ address: A.SV, abi, functionName: "getFeeGrowthGlobals", args: [ourId] });
  deadline = BigInt(Math.floor(Date.now() / 1000) + 600);
  await guarded("4 tiny swap HYPE->MONTRA in our pool", A.UR, swapData(ourKey, true, FEE_SWAP_HYPE, (q4 * 99n) / 100n, deadline), FEE_SWAP_HYPE);
  const fgAfter = await pub.readContract({ address: A.SV, abi, functionName: "getFeeGrowthGlobals", args: [ourId] });
  const expectedFee = (FEE_SWAP_HYPE * BigInt(FEE)) / 1_000_000n;
  say(`feeGrowthGlobal0 ${fgBefore[0]} -> ${fgAfter[0]} (expected fee ~${expectedFee} wei)`);
  if (fgAfter[0] <= fgBefore[0]) throw new Error("no fee growth after swap");
  note("afterSwap", { quoteOutMontraWei: q4, expectedFeeWei: expectedFee, feeGrowthGlobal0: { before: fgBefore[0], after: fgAfter[0] } });

  // ===== step 5: collect fees (decrease 0 + take pair) =====
  const bC0 = await bal();
  deadline = BigInt(Math.floor(Date.now() / 1000) + 600);
  const dec0 = enc([T.u256, T.u256, T.u128, T.u128, T.bytes], [tokenId, 0n, 0n, 0n, "0x"]);
  const takePair = enc([T.addr, T.addr, T.addr], [ZERO, A.MONTRA, WALLET]);
  const rC = await guarded("5 collect fees", A.POSM, modLiq([0x01, 0x11], [dec0, takePair], deadline));
  const bC1 = await bal();
  const gasC = rC.gasUsed * rC.effectiveGasPrice;
  const feeHype = bC1.hype - bC0.hype + gasC, feeMontra = bC1.montra - bC0.montra;
  say(`collected: HYPE ${feeHype} wei, MONTRA ${feeMontra} wei (expected HYPE ~${expectedFee})`);
  if (feeHype <= 0n) throw new Error("collected zero HYPE fee");
  note("fees", { collectedHypeWei: feeHype, collectedMontraWei: feeMontra, expectedHypeWei: expectedFee });

  // ===== step 6: remove all liquidity =====
  const sNow = await slot0(ourId); const posL = await pub.readContract({ address: A.POSM, abi, functionName: "getPositionLiquidity", args: [tokenId] });
  const e0 = (amt0(posL, sNow[0]) * 97n) / 100n, e1 = (amt1(posL, sNow[0]) * 97n) / 100n;
  const bR0 = await bal();
  deadline = BigInt(Math.floor(Date.now() / 1000) + 600);
  const decAll = enc([T.u256, T.u256, T.u128, T.u128, T.bytes], [tokenId, posL, e0, e1, "0x"]);
  const rR = await guarded("6 remove all liquidity", A.POSM, modLiq([0x01, 0x11], [decAll, takePair], deadline));
  const bR1 = await bal();
  const posAfter = await pub.readContract({ address: A.POSM, abi, functionName: "getPositionLiquidity", args: [tokenId] });
  const poolAfter = await liq(ourId);
  say(`removed: HYPE +${formatEther(bR1.hype - bR0.hype + rR.gasUsed * rR.effectiveGasPrice)} MONTRA +${formatEther(bR1.montra - bR0.montra)} posLiq=${posAfter} poolLiq=${poolAfter}`);
  if (posAfter !== 0n || poolAfter !== 0n) throw new Error("liquidity not fully removed");
  note("afterRemove", { returnedHypeWei: bR1.hype - bR0.hype + rR.gasUsed * rR.effectiveGasPrice, returnedMontraWei: bR1.montra - bR0.montra, positionLiquidity: posAfter, poolLiquidity: poolAfter });

  // ===== step 7: burn the position NFT =====
  deadline = BigInt(Math.floor(Date.now() / 1000) + 600);
  const burn = enc([T.u256, T.u128, T.u128, T.bytes], [tokenId, 0n, 0n, "0x"]);
  await guarded("7 burn position NFT", A.POSM, modLiq([0x03, 0x11], [burn, takePair], deadline));
  let burned = false;
  try { await pub.readContract({ address: A.POSM, abi, functionName: "ownerOf", args: [tokenId] }); } catch { burned = true; }
  say("NFT burned (ownerOf reverts):", burned); note("afterBurn", { nftBurned: burned });

  // ===== step 8: cleanup allowances =====
  await guarded("8a MONTRA.approve(Permit2, 0)", A.MONTRA, encodeFunctionData({ abi, functionName: "approve", args: [A.PERMIT2, 0n] }));
  await guarded("8b Permit2.approve(MONTRA->PositionManager, 0)", A.PERMIT2, encodeFunctionData({ abi, functionName: "approve", args: [A.MONTRA, A.POSM, 0n, 0] }));

  // ===== final accounting =====
  const bF = await bal(); say("final balances:", fmt(bF));
  const totalGas = gasSpent;
  const hypeDelta = bF.hype - b0.hype;
  const montraResidual = bF.montra - b0.montra;
  note("balancesAfter", { hypeWei: bF.hype, montraWei: bF.montra });
  note("accounting", {
    gasSpentHypeWei: totalGas, grossValueSentHypeWei: valueSent, walletHypeDeltaWei: hypeDelta,
    montraResidualWei: montraResidual, montraResidualApproxHype: (Number(formatEther(montraResidual)) / montraPerHype_ref).toFixed(6),
    note: "burned = gas + buy-side pool fee/slippage + (our swap fee goes to our own position, net ~0). cycling = capital returned as HYPE and MONTRA.",
  });
  say("wallet HYPE delta:", formatEther(hypeDelta), "| gas:", formatEther(totalGas), "| MONTRA residual:", formatEther(montraResidual));
}

main().catch((e) => { console.error("ABORT:", e.shortMessage || e.message); log.abort = String(e.shortMessage || e.message); save(); process.exit(1); });
