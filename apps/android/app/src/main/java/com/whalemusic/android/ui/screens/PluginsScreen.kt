package com.whalemusic.android.ui.screens

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.BugReport
import androidx.compose.material.icons.filled.Code
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Refresh
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ExposedDropdownMenuBox
import androidx.compose.material3.ExposedDropdownMenuDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.MenuAnchorType
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Tab
import androidx.compose.material3.TabRow
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.whalemusic.android.ui.WhaleUiState
import uniffi.whale_ffi_uniffi.FfiPluginMeta

/**
 * Plugin Hub screen supporting:
 * - Single JS plugin installation via URL, pasted code, or local `.js` picker
 * - Remote subscription management (add / remove / batch sync)
 * - Enable/disable toggles and `userVariables` configuration dialog (with secret masking)
 * - Plugin Debug Console (`debugPlugin`) and redacted log ring viewer (`listLogs`)
 */
@Composable
fun PluginsScreen(
    state: WhaleUiState,
    onInstallFromUrl: (String) -> Unit,
    onInstallFromCode: (String) -> Unit,
    onPickLocalPluginFile: () -> Unit,
    onSetPluginEnabled: (String, Boolean) -> Unit,
    onSetPluginUserVars: (String, Map<String, String>) -> Unit,
    onRemovePlugin: (String) -> Unit,
    onAddSubscription: (String, String) -> Unit,
    onRemoveSubscription: (String) -> Unit,
    onSyncSubscriptions: () -> Unit,
    onRunDebug: (String, String, String) -> Unit,
    onRefreshLogs: () -> Unit
) {
    var selectedSubTab by remember { mutableIntStateOf(0) }
    val subTabs = listOf("Sources", "Subscriptions", "Debug & Logs")

    var showInstallDialog by remember { mutableStateOf(false) }
    var editingUserVarsPlugin by remember { mutableStateOf<FfiPluginMeta?>(null) }

    Column(modifier = Modifier.fillMaxSize()) {
        TabRow(selectedTabIndex = selectedSubTab) {
            subTabs.forEachIndexed { idx, label ->
                Tab(
                    selected = selectedSubTab == idx,
                    onClick = { selectedSubTab = idx },
                    text = { Text(label) }
                )
            }
        }

        when (selectedSubTab) {
            0 -> {
                Column(modifier = Modifier.fillMaxSize()) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 16.dp, vertical = 10.dp),
                        horizontalArrangement = Arrangement.spacedBy(10.dp)
                    ) {
                        Button(onClick = { showInstallDialog = true }) {
                            Icon(Icons.Default.Add, contentDescription = null)
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("Install Plugin")
                        }
                        OutlinedButton(onClick = onPickLocalPluginFile) {
                            Icon(Icons.Default.Code, contentDescription = null)
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("Local .js")
                        }
                    }

                    LazyColumn(
                        contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp),
                        verticalArrangement = Arrangement.spacedBy(10.dp),
                        modifier = Modifier.fillMaxSize()
                    ) {
                        items(state.plugins, key = { it.id }) { plugin ->
                            Card(modifier = Modifier.fillMaxWidth()) {
                                Column(modifier = Modifier.padding(14.dp)) {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        verticalAlignment = Alignment.CenterVertically
                                    ) {
                                        Column(modifier = Modifier.weight(1f)) {
                                            Text(plugin.name, style = MaterialTheme.typography.titleMedium)
                                            Text(
                                                text = "v${plugin.version}${plugin.author?.let { " · $it" }.orEmpty()}",
                                                style = MaterialTheme.typography.bodySmall,
                                                color = MaterialTheme.colorScheme.onSurfaceVariant
                                            )
                                        }
                                        Switch(
                                            checked = plugin.enabled,
                                            onCheckedChange = { onSetPluginEnabled(plugin.id, it) }
                                        )
                                    }
                                    if (plugin.capabilities.isNotEmpty()) {
                                        Text(
                                            text = plugin.capabilities.joinToString(" · "),
                                            style = MaterialTheme.typography.labelSmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                                            maxLines = 2,
                                            overflow = TextOverflow.Ellipsis,
                                            modifier = Modifier.padding(top = 4.dp)
                                        )
                                    }
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.End
                                    ) {
                                        if (plugin.userVariables.isNotEmpty()) {
                                            TextButton(onClick = { editingUserVarsPlugin = plugin }) {
                                                Icon(Icons.Default.Settings, contentDescription = null)
                                                Spacer(modifier = Modifier.width(4.dp))
                                                Text("Variables")
                                            }
                                        }
                                        IconButton(onClick = { onRemovePlugin(plugin.id) }) {
                                            Icon(Icons.Default.DeleteOutline, contentDescription = "Remove")
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            1 -> {
                SubscriptionsPane(
                    subscriptions = state.subscriptions,
                    onAdd = onAddSubscription,
                    onRemove = onRemoveSubscription,
                    onSyncAll = onSyncSubscriptions
                )
            }

            2 -> {
                PluginDebugConsolePane(
                    state = state,
                    onRunDebug = onRunDebug,
                    onRefreshLogs = onRefreshLogs
                )
            }
        }
    }

    if (showInstallDialog) {
        InstallPluginDialog(
            onDismiss = { showInstallDialog = false },
            onInstallUrl = {
                onInstallFromUrl(it)
                showInstallDialog = false
            },
            onInstallCode = {
                onInstallFromCode(it)
                showInstallDialog = false
            }
        )
    }

    editingUserVarsPlugin?.let { plugin ->
        UserVariablesDialog(
            plugin = plugin,
            onDismiss = { editingUserVarsPlugin = null },
            onSave = { vars ->
                onSetPluginUserVars(plugin.id, vars)
                editingUserVarsPlugin = null
            }
        )
    }
}

@Composable
private fun SubscriptionsPane(
    subscriptions: List<uniffi.whale_ffi_uniffi.FfiSubscription>,
    onAdd: (String, String) -> Unit,
    onRemove: (String) -> Unit,
    onSyncAll: () -> Unit
) {
    var showAddDialog by remember { mutableStateOf(false) }

    Column(modifier = Modifier.fillMaxSize()) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Button(onClick = { showAddDialog = true }) {
                Icon(Icons.Default.Add, contentDescription = null)
                Spacer(modifier = Modifier.width(6.dp))
                Text("Add Subscription")
            }
            OutlinedButton(onClick = onSyncAll) {
                Icon(Icons.Default.Sync, contentDescription = null)
                Spacer(modifier = Modifier.width(6.dp))
                Text("Sync All")
            }
        }

        LazyColumn(
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.fillMaxSize()
        ) {
            items(subscriptions, key = { it.id }) { sub ->
                Card(modifier = Modifier.fillMaxWidth()) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(14.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(sub.name, style = MaterialTheme.typography.titleSmall)
                            Text(
                                text = sub.url,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis
                            )
                        }
                        IconButton(onClick = { onRemove(sub.id) }) {
                            Icon(Icons.Default.DeleteOutline, contentDescription = "Delete")
                        }
                    }
                }
            }
        }
    }

    if (showAddDialog) {
        var name by remember { mutableStateOf("") }
        var url by remember { mutableStateOf("") }
        AlertDialog(
            onDismissRequest = { showAddDialog = false },
            title = { Text("Add Plugin Subscription") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(
                        value = name,
                        onValueChange = { name = it },
                        label = { Text("Name") },
                        singleLine = true
                    )
                    OutlinedTextField(
                        value = url,
                        onValueChange = { url = it },
                        label = { Text("Subscription JSON URL") },
                        singleLine = true
                    )
                }
            },
            confirmButton = {
                TextButton(
                    enabled = url.isNotBlank(),
                    onClick = {
                        onAdd(name, url)
                        showAddDialog = false
                    }
                ) { Text("Add") }
            },
            dismissButton = {
                TextButton(onClick = { showAddDialog = false }) { Text("Cancel") }
            }
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun PluginDebugConsolePane(
    state: WhaleUiState,
    onRunDebug: (String, String, String) -> Unit,
    onRefreshLogs: () -> Unit
) {
    var selectedPluginId by remember(state.plugins) {
        mutableStateOf(state.plugins.firstOrNull()?.id.orEmpty())
    }
    var method by remember { mutableStateOf("search") }
    var argsJson by remember { mutableStateOf("[\"hello\", 1, \"music\"]") }
    var pluginMenuExpanded by remember { mutableStateOf(false) }

    LazyColumn(
        contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp),
        modifier = Modifier.fillMaxSize()
    ) {
        item {
            Card(modifier = Modifier.fillMaxWidth()) {
                Column(
                    modifier = Modifier.padding(14.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp)
                ) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(Icons.Default.BugReport, contentDescription = null)
                        Spacer(modifier = Modifier.width(6.dp))
                        Text("Plugin Debug Console", style = MaterialTheme.typography.titleMedium)
                    }

                    ExposedDropdownMenuBox(
                        expanded = pluginMenuExpanded,
                        onExpandedChange = { pluginMenuExpanded = !pluginMenuExpanded }
                    ) {
                        val name = state.plugins.firstOrNull { it.id == selectedPluginId }?.name
                            ?: "Select plugin"
                        OutlinedTextField(
                            value = name,
                            onValueChange = {},
                            readOnly = true,
                            label = { Text("Plugin") },
                            trailingIcon = {
                                ExposedDropdownMenuDefaults.TrailingIcon(expanded = pluginMenuExpanded)
                            },
                            modifier = Modifier
                                .menuAnchor(MenuAnchorType.PrimaryNotEditable)
                                .fillMaxWidth()
                        )
                        ExposedDropdownMenu(
                            expanded = pluginMenuExpanded,
                            onDismissRequest = { pluginMenuExpanded = false }
                        ) {
                            state.plugins.forEach { plugin ->
                                DropdownMenuItem(
                                    text = { Text(plugin.name) },
                                    onClick = {
                                        selectedPluginId = plugin.id
                                        pluginMenuExpanded = false
                                    }
                                )
                            }
                        }
                    }

                    OutlinedTextField(
                        value = method,
                        onValueChange = { method = it },
                        label = { Text("Method (search / getMediaSource / getLyric / getTopLists)") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )

                    OutlinedTextField(
                        value = argsJson,
                        onValueChange = { argsJson = it },
                        label = { Text("Args JSON Array") },
                        modifier = Modifier.fillMaxWidth()
                    )

                    if (state.isDebuggingPlugin) {
                        LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
                    }

                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        Button(
                            enabled = selectedPluginId.isNotBlank() && !state.isDebuggingPlugin,
                            onClick = { onRunDebug(selectedPluginId, method, argsJson) }
                        ) {
                            Icon(Icons.Default.PlayArrow, contentDescription = null)
                            Spacer(modifier = Modifier.width(4.dp))
                            Text("Execute")
                        }
                        OutlinedButton(onClick = onRefreshLogs) {
                            Icon(Icons.Default.Refresh, contentDescription = null)
                            Spacer(modifier = Modifier.width(4.dp))
                            Text("Logs")
                        }
                    }

                    state.debugResult?.let { res ->
                        Text(
                            text = if (res.ok) "OK (${res.durationMs} ms)" else "FAILED (${res.durationMs} ms)",
                            style = MaterialTheme.typography.labelLarge,
                            color = if (res.ok) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.error
                        )
                        res.error?.let {
                            Text(
                                text = it,
                                style = MaterialTheme.typography.bodySmall,
                                color = MaterialTheme.colorScheme.error,
                                fontFamily = FontFamily.Monospace
                            )
                        }
                        res.rawJson?.let {
                            Text(
                                text = it.take(1500),
                                style = MaterialTheme.typography.bodySmall,
                                fontFamily = FontFamily.Monospace
                            )
                        }
                    }
                }
            }
        }

        item {
            Text(
                text = "Redacted Log Ring (${state.logs.size})",
                style = MaterialTheme.typography.titleSmall
            )
        }

        items(state.logs) { log ->
            Text(
                text = "[${log.level}] ${log.pluginId}: ${log.message}",
                style = MaterialTheme.typography.bodySmall,
                fontFamily = FontFamily.Monospace,
                color = if (log.level.equals("ERROR", ignoreCase = true)) {
                    MaterialTheme.colorScheme.error
                } else {
                    MaterialTheme.colorScheme.onSurfaceVariant
                }
            )
        }
    }
}

@Composable
private fun InstallPluginDialog(
    onDismiss: () -> Unit,
    onInstallUrl: (String) -> Unit,
    onInstallCode: (String) -> Unit
) {
    var modeTab by remember { mutableIntStateOf(0) }
    var urlText by remember { mutableStateOf("") }
    var codeText by remember { mutableStateOf("") }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Install MusicFree JS Plugin") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                TabRow(selectedTabIndex = modeTab) {
                    Tab(selected = modeTab == 0, onClick = { modeTab = 0 }, text = { Text("URL") })
                    Tab(selected = modeTab == 1, onClick = { modeTab = 1 }, text = { Text("Paste JS") })
                }
                if (modeTab == 0) {
                    OutlinedTextField(
                        value = urlText,
                        onValueChange = { urlText = it },
                        label = { Text("Plugin .js URL") },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                } else {
                    OutlinedTextField(
                        value = codeText,
                        onValueChange = { codeText = it },
                        label = { Text("Plugin JavaScript code") },
                        minLines = 5,
                        maxLines = 8,
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = {
                    if (modeTab == 0) onInstallUrl(urlText) else onInstallCode(codeText)
                }
            ) { Text("Install") }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        }
    )
}

@Composable
private fun UserVariablesDialog(
    plugin: FfiPluginMeta,
    onDismiss: () -> Unit,
    onSave: (Map<String, String>) -> Unit
) {
    val values = remember(plugin.id) {
        mutableStateMapOf<String, String>().apply {
            putAll(plugin.userVarsValues)
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("${plugin.name} Variables") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                plugin.userVariables.forEach { spec ->
                    OutlinedTextField(
                        value = values[spec.key].orEmpty(),
                        onValueChange = { values[spec.key] = it },
                        label = { Text(spec.name) },
                        supportingText = spec.hint?.let { hint -> { Text(hint) } },
                        visualTransformation = if (spec.secret) {
                            PasswordVisualTransformation()
                        } else {
                            VisualTransformation.None
                        },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth()
                    )
                }
            }
        },
        confirmButton = {
            TextButton(onClick = { onSave(values.toMap()) }) {
                Text("Save")
            }
        },
        dismissButton = {
            TextButton(onClick = onDismiss) {
                Text("Cancel")
            }
        }
    )
}
