package com.lmi.carrierfix;

import android.view.View;

import java.util.Map;
import java.util.WeakHashMap;

import de.robv.android.xposed.IXposedHookLoadPackage;
import de.robv.android.xposed.XC_MethodHook;
import de.robv.android.xposed.XposedBridge;
import de.robv.android.xposed.XposedHelpers;
import de.robv.android.xposed.callbacks.XC_LoadPackage;

/**
 * 锁屏状态栏运营商被压成一根竖线的修复（跨 ROM / 跨 build 版）。
 *
 * 根因（HyperOS4 lmi 实测）：MiuiCarrierTextLayout.onMeasure 用 getMeasuredWidth() 上报自身宽度，
 * 而决定子 View 宽度的 setCarrierMaxWidth 走 handler.postDelayed(10ms) 异步下发。
 * 一旦某一帧父容器把宽度收缩到 31px（= 分隔符宽度），后续每帧 widthSpec 都是 0/31，
 * 算出的 maxWidth 变负，且新任务会 removeCallbacks 掉上一帧那个正确的任务，形成永久死锁。
 *
 * 修复：锁屏实例的 widthSpec 固定为 AT_MOST(屏宽)，onMeasure 内部自己会 clamp 到
 * status_bar_keyguard_carrier_max_width(200dp)，每帧算出的值一致，异步任务不再被取消。
 *
 * 兼容策略（v1.1）：
 *  1. 类不存在时只打日志，不抛异常，不影响 SystemUI；
 *  2. 不写死资源 id，先按行为判定（反射 getKeyguardHeaderLayout()/getQsHeaderLayout()），
 *     失败再按资源名 "keyguard_carrier_layout" 判定，最后才退回旧硬编码 id；
 *  3. 父容器若已给出合理的精确宽度（说明该 ROM 没有此 bug），直接放行不干预。
 */
public class Hook implements IXposedHookLoadPackage {

    private static final String TAG = "[CarrierFix] ";
    private static final String CLS_LAYOUT = "com.android.systemui.controlcenter.shade.MiuiCarrierTextLayout";
    private static final String CLS_CARRIER = "com.android.systemui.controlcenter.shade.ControlCenterCarrierText";

    private static final String NAME_KEYGUARD_LAYOUT = "keyguard_carrier_layout";
    /** HyperOS4 lmi(OS4.0.2.0.XJKCNXM) 上该 View 的 resource id，仅作最后兜底 */
    private static final int ID_FALLBACK = 0x7f0b05e2;

    private static final Map<Object, Boolean> sCache = new WeakHashMap<Object, Boolean>();
    private static boolean sLoggedSpec = false;

    @Override
    public void handleLoadPackage(XC_LoadPackage.LoadPackageParam lpparam) throws Throwable {
        if (!"com.android.systemui".equals(lpparam.packageName)) {
            return;
        }
        ClassLoader cl = lpparam.classLoader;
        hookLayout(cl);
        hookCarrier(cl);
    }

    private static void hookLayout(ClassLoader cl) {
        try {
            Class<?> cls = XposedHelpers.findClassIfExists(CLS_LAYOUT, cl);
            if (cls == null) {
                XposedBridge.log(TAG + "本 ROM 无 MiuiCarrierTextLayout，跳过（不需要此修复）");
                return;
            }
            XposedHelpers.findAndHookMethod(cls, "onMeasure", int.class, int.class, new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    try {
                        View v = (View) param.thisObject;
                        if (v == null || !isKeyguardInstance(v)) {
                            return;
                        }
                        int spec = ((Integer) param.args[0]).intValue();
                        int mode = View.MeasureSpec.getMode(spec);
                        int size = View.MeasureSpec.getSize(spec);
                        int screen = v.getResources().getDisplayMetrics().widthPixels;
                        // 父容器已给出合理的精确宽度，说明这条 ROM 没这个 bug，尊重它
                        if (mode == View.MeasureSpec.EXACTLY && size >= screen / 2) {
                            return;
                        }
                        param.args[0] = View.MeasureSpec.makeMeasureSpec(screen, View.MeasureSpec.AT_MOST);
                        if (!sLoggedSpec) {
                            sLoggedSpec = true;
                            XposedBridge.log(TAG + "keyguard carrier widthSpec " + size
                                    + " -> AT_MOST(" + screen + ")");
                        }
                    } catch (Throwable t) {
                        XposedBridge.log(TAG + "onMeasure hook 内部异常");
                        XposedBridge.log(t);
                    }
                }
            });
            XposedBridge.log(TAG + "hook onMeasure OK");
        } catch (Throwable t) {
            XposedBridge.log(TAG + "hook onMeasure FAILED");
            XposedBridge.log(t);
        }
    }

    private static void hookCarrier(ClassLoader cl) {
        try {
            Class<?> cls = XposedHelpers.findClassIfExists(CLS_CARRIER, cl);
            if (cls == null) {
                XposedBridge.log(TAG + "本 ROM 无 ControlCenterCarrierText，跳过 setMaxWidth 钩子");
                return;
            }
            XposedHelpers.findAndHookMethod(cls, "setMaxWidth", int.class, new XC_MethodHook() {
                @Override
                protected void beforeHookedMethod(MethodHookParam param) {
                    if (((Integer) param.args[0]).intValue() < 0) {
                        param.setResult(null);
                    }
                }
            });
            XposedBridge.log(TAG + "hook setMaxWidth OK");
        } catch (Throwable t) {
            XposedBridge.log(TAG + "hook setMaxWidth FAILED");
            XposedBridge.log(t);
        }
    }

    private static boolean isKeyguardInstance(View v) {
        Boolean cached = sCache.get(v);
        if (cached != null) {
            return cached.booleanValue();
        }
        boolean r = detectKeyguard(v);
        sCache.put(v, Boolean.valueOf(r));
        XposedBridge.log(TAG + "instance " + v.getClass().getSimpleName()
                + " id=0x" + Integer.toHexString(v.getId()) + " keyguard=" + r);
        return r;
    }

    private static boolean detectKeyguard(View v) {
        // 1) 行为判定：私有方法 getKeyguardHeaderLayout()
        try {
            Object o = XposedHelpers.callMethod(v, "getKeyguardHeaderLayout");
            if (o instanceof Boolean) {
                if (!((Boolean) o).booleanValue()) {
                    return false;
                }
                try {
                    Object q = XposedHelpers.callMethod(v, "getQsHeaderLayout");
                    if (q instanceof Boolean && ((Boolean) q).booleanValue()) {
                        return false;
                    }
                } catch (Throwable ignored) {
                }
                return true;
            }
        } catch (Throwable ignored) {
        }
        // 2) 资源名判定：资源 id 每个 build 都可能变，名字不变
        try {
            int id = v.getId();
            if (id != View.NO_ID
                    && NAME_KEYGUARD_LAYOUT.equals(v.getResources().getResourceEntryName(id))) {
                return true;
            }
        } catch (Throwable ignored) {
        }
        // 3) 兜底：旧硬编码 id
        return v.getId() == ID_FALLBACK;
    }
}
