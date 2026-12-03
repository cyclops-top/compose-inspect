package dev.composeinspect.gradle;

import com.android.build.api.component.analytics.AnalyticsEnabledApplicationVariant;
import com.android.build.api.variant.ApplicationVariant;
import com.android.build.gradle.internal.component.ApkCreationConfig;
import com.android.build.gradle.tasks.PackageAndroidArtifact;
import org.gradle.api.file.FileCollection;

/** AGP exposes final DEX only internally. Use the same inputs as its APK packager. */
final class PackagingDex {
    static FileCollection inputs(ApplicationVariant variant) {
        if (variant instanceof AnalyticsEnabledApplicationVariant wrapper) variant = wrapper.getDelegate();
        if (!(variant instanceof ApkCreationConfig config)) return null;
        return PackageAndroidArtifact.CreationAction.Companion.getDexFolders(config);
    }
}
